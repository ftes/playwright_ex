defmodule Playwright.Test.ServerTrace do
  @moduledoc """
  The server's side of a test in its trace (Elixir only): the app under test runs in the test's
  VM, so its request and LiveView processes can report to the trace of the test whose browser
  they serve.

  For a test that traces (`trace` not `:off`), a process that belongs to it adds:

    * its `Logger` output, on the trace's Console tab (`:error` and up as errors), as the test's
      `server-log` attachment, and under `# Server log` in `error-context.md` of a failure;
    * spans (a request, a LiveView event, a query) as steps under the browser action or step in
      flight when they started, a span that failed (`:error`) shown as failed. A failed span
      doesn't fail the test.

  A server process doesn't know its test: `adopt/1` tells it, from a process that leads to the
  test (the test's own, a `Task` of it, or the Ecto sandbox owner it started). A plug or a
  LiveView hook calls it with what the browser sent, such as the Ecto sandbox metadata in the
  user agent (see "Ecto sandbox" in the Testing with ExUnit guide). The processes it starts with
  `$callers` (its `Task`s, `assign_async`) belong to the same test. Fluffy does all of this for a
  Phoenix app.

  The spans come from telemetry handlers (this library doesn't depend on `:telemetry`), which run
  in the process that emits the event: `start_span/0` and `stop_span/3` for an event with a
  `:start` and a `:stop`, `span/4` for one that reports its duration at its end:

      def handle_event([:my_app, :repo, :query], %{total_time: time}, metadata, _config) do
        if ServerTrace.tracing?() do
          stop = System.monotonic_time()
          ServerTrace.span(metadata.query, stop - time, stop, params: [params: metadata.params])
        end
      end

  Outside a traced test each function returns at once, after a process dictionary read.

  The log lines are those the configured `Logger` level lets through: with
  `config :logger, level: :warning` (Phoenix's `config/test.exs`), warnings and errors. To trace
  more without more console output, lower the level and raise the console handler's:

      config :logger, level: :debug
      config :logger, :default_handler, level: :warning

  `Playwright.Test` adds a `:logger` handler for this when its pool starts (and removes it when
  it stops); a line of a process that belongs to no traced test costs it two process dictionary
  reads. It formats lines with the console's formatter, and doesn't change what other handlers
  and `ExUnit.CaptureLog` get.
  """

  alias Playwright.Test.Recorder
  alias Playwright.Test.Results

  # Whether the calling process has a row in the pool's table (adopted, or detached from the test
  # of its `$callers`), and its open spans (`start_span/0`), innermost first:
  # `{id, start, parent_id}`.
  @adopted {__MODULE__, :adopted}
  @spans {__MODULE__, :spans}

  @typedoc "A span of `start_span/0`, or `nil` outside a traced test."
  @type span :: String.t() | nil

  @typedoc """
  `:params`, a map or keyword list shown in the step's Call tab (values `inspect`ed unless they
  are strings), and `:error`, a message that marks the step as failed (an exception, a 5xx).
  """
  @type span_option :: {:params, map() | keyword()} | {:error, String.t() | nil}

  @doc """
  Makes the calling process (a request, a LiveView) belong to the test of `pid`, for the rest of
  its life or until `forget/0`: `pid` is the test's process, or one with it in its `$callers` or
  `$ancestors` (one level), such as the Ecto sandbox owner of the test. Returns the test's pid,
  or `nil` when `pid` leads to no running test that traces: the process then belongs to no test,
  as after `forget/0`, also when its `$callers` lead to one. Adopted for another test, the process
  drops the spans it left open for the last one.
  """
  @spec adopt(pid()) :: pid() | nil
  def adopt(pid) when is_pid(pid) do
    with true <- Results.started?(),
         test_pid when is_pid(test_pid) <- test_of(pid),
         recorder when is_pid(recorder) <- traced_recorder(test_pid) do
      if recorder() != recorder, do: Process.delete(@spans)
      :ets.insert(Results.table(), {{:adopted, self()}, test_pid, recorder})
      Process.put(@adopted, true)
      test_pid
    else
      _ ->
        forget()
        nil
    end
  end

  @doc """
  Undoes `adopt/1`: a process serving several tests in turn (an HTTP keep-alive connection)
  calls it where a request ends. The process then belongs to no test, also when its `$callers`
  lead to an adopted one (a `Task` of a request), and neither do the processes it starts from
  then on, until it adopts one again. Its open spans are dropped.
  """
  @spec forget() :: :ok
  def forget do
    Process.delete(@spans)
    if Results.started?(), do: detach(callers_recorder())
    :ok
  end

  # Detached from its callers' test until it ends (`forget_test/1` deletes the row), or without
  # a row when they lead to none.
  defp detach(recorder) when is_pid(recorder) do
    :ets.insert(Results.table(), {{:adopted, self()}, :detached, recorder})
    Process.put(@adopted, true)
  end

  defp detach(nil), do: if(Process.delete(@adopted), do: :ets.delete(Results.table(), {:adopted, self()}))

  @doc "Whether the calling process belongs to a test that traces: a guard for costly event data."
  @spec tracing?() :: boolean()
  def tracing?, do: recorder() != nil

  @doc """
  Starts a span in the calling process: its parent is the process's innermost open span, else
  the test's innermost browser action or step in flight. Returns the span for `stop_span/3`, or
  `nil` outside a traced test.
  """
  @spec start_span() :: span()
  def start_span do
    case recorder() do
      nil ->
        nil

      recorder ->
        spans = Process.get(@spans, [])

        parent =
          case spans do
            [{id, _start, _parent} | _] -> id
            [] -> call(recorder, :in_flight)
          end

        id = span_id()
        Process.put(@spans, [{id, System.monotonic_time(), parent} | spans])
        id
    end
  end

  @doc """
  Ends the span of `start_span/0` (`nil` does nothing) as a step `title` of the test's trace,
  with `options` (`t:span_option/0`).
  """
  @spec stop_span(span(), String.t(), [span_option()]) :: :ok
  def stop_span(span, title, options \\ [])
  def stop_span(nil, _title, _options), do: :ok

  def stop_span(span, title, options) when is_binary(span) and is_binary(title) do
    case List.keytake(Process.get(@spans, []), span, 0) do
      {{^span, start, parent}, spans} ->
        Process.put(@spans, spans)

        case recorder() do
          nil -> :ok
          recorder -> append_span(recorder, span, parent, title, start, System.monotonic_time(), options)
        end

      nil ->
        :ok
    end
  end

  @doc """
  A span that already ended, from `start` to `stop` (`System.monotonic_time/0` units), as a step
  `title` with `options` (`t:span_option/0`): for an event that reports its duration at its end.
  Its parent is the process's innermost open span, else the test's innermost browser action or
  step that started before `start` and is still in flight (one that ended in between is missed).
  """
  @spec span(String.t(), integer(), integer(), [span_option()]) :: :ok
  def span(title, start, stop, options \\ []) when is_binary(title) and is_integer(start) and is_integer(stop) do
    case recorder() do
      nil ->
        :ok

      recorder ->
        parent =
          case Process.get(@spans, []) do
            [{id, _start, _parent} | _] -> id
            [] -> {:at, monotonic_time(start)}
          end

        append_span(recorder, span_id(), parent, title, start, stop, options)
    end
  end

  defp span_id, do: "server@#{System.unique_integer([:positive])}"

  defp append_span(recorder, id, parent, title, start, stop, options) do
    params = Map.new(Keyword.get(options, :params, []), fn {name, value} -> {to_string(name), preview(value)} end)
    error = options[:error]

    # Upstream's `appendBeforeActionForStep` and `appendAfterActionForStep` events
    # (`packages/playwright/src/worker/testTracing.ts`), a step of category `test.step` without
    # a stack. `parentId` is set by the recorder (`{:at, time}`) or here.
    before = %{
      type: "before",
      callId: id,
      parentId: parent,
      startTime: monotonic_time(start),
      class: "Test",
      method: "test.step",
      title: title,
      params: params,
      stack: []
    }

    after_event = %{type: "after", callId: id, endTime: monotonic_time(stop), error: error && %{message: error}}
    call(recorder, {:span, before, after_event})
    :ok
  end

  defp preview(value) when is_binary(value), do: value
  defp preview(value), do: inspect(value, limit: 50, printable_limit: 1000)

  ## The calling process's test

  # The recorder of the calling process's test, through its adoption or its `$callers`' (the
  # nearest with a row: adopted, or detached by `forget/0`), or `nil`. Cheap for a process that
  # belongs to no test: one or two process dictionary reads.
  @doc false
  def recorder do
    adopted? = Process.get(@adopted)
    callers = Process.get(:"$callers")

    if (adopted? || callers) && Results.started?() do
      pids = if adopted?, do: [self() | List.wrap(callers)], else: List.wrap(callers)
      nearest_recorder(pids)
    end
  end

  defp callers_recorder do
    callers = List.wrap(Process.get(:"$callers"))
    if callers != [], do: nearest_recorder(callers)
  end

  defp nearest_recorder(pids) do
    Enum.reduce_while(pids, nil, fn pid, nil ->
      case :ets.lookup(Results.table(), {:adopted, pid}) do
        [{_key, :detached, _recorder}] -> {:halt, nil}
        [{_key, _test_pid, recorder}] -> {:halt, recorder}
        [] -> {:cont, nil}
      end
    end)
  end

  # The test of `pid`: itself, or the nearest in its `$callers`, then its `$ancestors`.
  defp test_of(pid) do
    cond do
      test?(pid) ->
        pid

      node(pid) == node() ->
        case Process.info(pid, :dictionary) do
          {:dictionary, dictionary} ->
            pids = List.wrap(dictionary[:"$callers"]) ++ List.wrap(dictionary[:"$ancestors"])
            Enum.find(pids, &(is_pid(&1) and test?(&1)))

          nil ->
            nil
        end

      true ->
        nil
    end
  end

  defp test?(pid), do: match?({:test, _}, Results.scope(pid))

  defp traced_recorder(test_pid) do
    case Recorder.registration(test_pid) do
      %{trace: [{:mode, mode} | _]} when mode != :off -> Recorder.lookup(test_pid)
      _ -> nil
    end
  end

  @doc false
  # A log line of the calling process's test (`Playwright.Test.ServerTrace.LoggerHandler`):
  # `level`, its formatted `text`, `time` its system time in microseconds.
  def log(recorder, level, text, time) do
    # Upstream's `appendStdioToTrace` event (`testTracing.ts`): the trace viewer's Console tab
    # shows it, `stderr` as an error. Elixir only: `:error` and up are `stderr`.
    type = if Logger.compare_levels(level, :error) == :lt, do: "stdout", else: "stderr"

    native =
      System.monotonic_time() - System.convert_time_unit(System.os_time(:microsecond) - time, :microsecond, :native)

    call(recorder, {:log, %{type: type, timestamp: monotonic_time(native), text: text}})
  end

  defp call(recorder, message), do: Recorder.server_call(recorder, message)

  # `TestTracing`'s `monotonicTime()` of a `System.monotonic_time/0` value: milliseconds, three
  # decimals, since the VM started.
  defp monotonic_time(native) do
    start = :erlang.system_info(:start_time)
    Float.floor(System.convert_time_unit(native - start, :native, :microsecond) / 1000, 3)
  end

  ## The recorder's part (`Playwright.Test.Recorder`'s state `server`)

  @doc false
  # The recorder's state: its test's steps in flight, newest first (`{call_id, start_time}`), and
  # the server's log lines, newest first.
  def new, do: %{in_flight: [], log: []}

  @doc false
  # A trace event of the test's own (`Recorder.append_trace_event/2`): its steps in flight.
  def track(state, %{type: "before", callId: id, startTime: time}),
    do: %{state | in_flight: [{id, time} | state.in_flight]}

  def track(state, %{type: "after", callId: id}),
    do: %{state | in_flight: List.keydelete(state.in_flight, id, 0)}

  def track(state, _event), do: state

  @doc false
  # A `server_call/2` in the recorder: `{reply, state, trace events to append, oldest first}`.
  def handle(:in_flight, state) do
    case state.in_flight do
      [{id, _time} | _] -> {id, state, []}
      [] -> {nil, state, []}
    end
  end

  def handle({:span, %{parentId: {:at, time}} = before, after_event}, state) do
    parent = Enum.find_value(state.in_flight, fn {id, start} -> if start <= time, do: id end)
    {:ok, state, [%{before | parentId: parent}, after_event]}
  end

  def handle({:span, before, after_event}, state), do: {:ok, state, [before, after_event]}
  def handle({:log, event}, state), do: {:ok, %{state | log: [event | state.log]}, [event]}

  @doc false
  # At the test's end (`Recorder`'s `collect_all`): the server's log, ANSI escapes stripped, as
  # the `server-log` attachment of the test `this` (its registration with `_tracing`). Returns
  # the log, or `nil` without lines.
  def attach_log(_this, %{log: []}), do: nil

  def attach_log(this, %{log: log}) do
    text =
      log
      |> Enum.reverse()
      |> Enum.map_join("\n", &Playwright.Isomorphic.StringUtils.strip_ansi_escapes(&1.text))

    Playwright.Test.TestInfo.attachments_push(this, %{name: "server-log", contentType: "text/plain", body: text})
    text
  end

  @doc false
  # The adoptions of the recorder `recorder`'s test, at its end: its processes belong to no test
  # from then on.
  def forget_test(recorder), do: :ets.match_delete(Results.table(), {{:adopted, :_}, :_, recorder})
end
