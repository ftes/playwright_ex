defmodule Playwright.Test.Results do
  @moduledoc false
  # The registered tests (`use Playwright.Test`): their results, recorders and rows of
  # `Playwright.Test`'s table. In the pool's process (`Playwright.Test.Pool`, which hands it
  # these requests), so a test's end reaches the pool before its scope's release: one mailbox.
  #
  # A module's registration (`register_module/2`): its `setup_all` process, for the context
  # defaults of the contexts it creates.
  #
  # A test's result (`watch/2`, `result/2`): passed when the `test` macro marked the end of its
  # body (`{:passed, pid}`) and its process then exited `:shutdown`, as ExUnit's runner ends it,
  # and no `Playwright.Test.on_exit/2` callback failed after it (`{:failed_in_teardown, pid,
  # failure}`). The messages a test process sends arrive before its `DOWN`.

  alias Playwright.Test.Pool
  alias Playwright.Test.TestInfo

  # ExUnit kills a test's process past its timeout; so can a test. No stacktrace either way.
  @killed "The test process was killed (ExUnit's timeout, or an explicit kill)."
  # A marked test that raised nothing in its body and did not pass.
  @outside "The test failed outside its body (setup, context pattern or a linked process); see ExUnit's output."

  @doc "`Playwright.Test`'s table (public, owned by the pool): test, recorder, context, driver and test info rows."
  def table, do: __MODULE__

  @doc "Whether the pool runs (its table exists)."
  def started?, do: :ets.whereis(table()) != :undefined

  @doc "The failure of a test whose process was killed."
  def killed, do: @killed

  @doc "The failure of a marked test that failed outside its body."
  def outside, do: @outside

  @doc """
  Monitors the test process `pid`, once. `marked`: `false`, or the failure of a test whose `test`
  macro marks the end of the body and that raised nothing in it.
  """
  def watch(pid, marked) do
    Pool.ensure_started()
    GenServer.call(Pool, {:watch, pid, Pool.parent(pid), marked}, :infinity)
  end

  @doc """
  Sends `message` (`{:passed, pid}`, `{:failed, pid, failure}`, or `{:failed_in_teardown, pid,
  failure}` from an `on_exit` callback) if the pool runs.
  """
  def notify(message) do
    if pid = Process.whereis(Pool), do: send(pid, message)
    :ok
  end

  @doc """
  The result of the test `pid` once its process ended, waiting up to `timeout` ms:
  `{:passed, []}`, `{:failed, failures}` (`{kind, reason, stacktrace}` as ExUnit's, or a
  message), or `{nil, []}` when unknown (not watched, not marked, or past the wait).
  """
  def result(pid, timeout) do
    if Process.whereis(Pool), do: GenServer.call(Pool, {:result, pid}, timeout), else: {nil, []}
  catch
    :exit, _ -> {nil, []}
  end

  @doc """
  ExUnit's verdict of the ended test `pid` as the runner knows it (`:passed` or `:failed`, `nil`
  if unknown), which its artifacts go by: a test of `Playwright.Test.fail/2` whose body failed as
  expected passed, unless an error followed (an `on_exit/1,2` callback's).
  """
  def reported(pid), do: ended(pid)[:reported]

  @doc """
  The status the end of the ended test `pid`'s body decided (`:passed`, `:failed` or
  `:timed_out`, `Playwright.Test.__end_of_body__/5`'s), `nil` without one (a failed `setup`, a
  raise under `--breakpoints`, another macro's test).
  """
  def end_of_body_status(pid), do: ended(pid)[:status]

  defp ended(pid) do
    if Process.whereis(Pool), do: GenServer.call(Pool, {:ended, pid}, :infinity), else: %{}
  end

  @doc "How long the ended test `pid` ran, in ms, from its `watch/2` to its exit; `nil` if unknown."
  def duration(pid) do
    if Process.whereis(Pool), do: GenServer.call(Pool, {:duration, pid}, :infinity)
  end

  @doc """
  Notes the calling process, ExUnit's `on_exit` runner, as the one that finishes the test
  `test_pid` (`Playwright.Test.__finish__/2`): when it exits, the pool drops the test's
  `keep_info/2` row and result, and releases the test's holds if the finish did not (ExUnit
  killed it past the timeout), as a failed scope's.
  """
  def finishing(test_pid) do
    if Process.whereis(Pool), do: GenServer.cast(Pool, {:finishing, test_pid, self()})
    :ok
  end

  @doc """
  Keeps `info` (`Playwright.Test.info/1`'s, of the ended test `test_pid`) until the process
  that finishes it (`finishing/1`) exits: for the test's `on_exit` callbacks that run after its
  registration's.
  """
  def keep_info(test_pid, info) do
    :ets.insert(table(), {{:info, test_pid}, info})
    :ok
  end

  @doc "Whether one of `pids` is a test at its registration's `on_exit` (`keep_info/2`), which closes its contexts."
  def finished?(pids), do: started?() and Enum.any?(pids, &:ets.member(table(), {:info, &1}))

  @doc "Forgets the result of the test `pid`."
  def forget(pid) do
    if Process.whereis(Pool), do: GenServer.cast(Pool, {:forget, pid})
    :ok
  end

  @doc """
  The recorder of the registered test `test_pid` (`Playwright.Test.Recorder`), started on the
  first call; `nil` once the test's `take/1` ran.
  """
  def recorder(test_pid) do
    case :ets.lookup(table(), {:recorder, test_pid}) do
      [{_key, pid}] -> pid
      [] -> GenServer.call(Pool, {:recorder, test_pid}, :infinity)
    end
  end

  @doc "Unregisters the test `test_pid`: its registration row and its recorder (each `nil` if none)."
  def take(test_pid), do: GenServer.call(Pool, {:take, test_pid}, :infinity)

  @doc """
  Notes `pid` as a process that, before it was registered, created a context or called
  `BrowserPool.browser/1`, until it exits.
  """
  def note_unregistered(pid) do
    if :ets.insert_new(table(), {{:unregistered, pid}}), do: GenServer.cast(Pool, {:monitor, pid})
    :ok
  end

  @doc """
  Registers the `setup_all` process `pid` of a module (`use Playwright.Test`) with `defaults`
  (its `context_options` and `timeouts`), once, until it exits.
  """
  def register_module(pid, defaults) do
    # Once (a case template's body and its `using` may both bring it).
    if :ets.insert_new(table(), {{:module, pid}, defaults}), do: GenServer.cast(Pool, {:monitor, pid})

    :ok
  end

  @doc """
  The registration of `pid` tagged by its kind: `{:test, test}` for a running test,
  `{:module, module}` for a module's `setup_all` process, or `nil`.
  """
  def scope(pid) do
    # One select, a key lookup per clause.
    match = for tag <- [:test, :module], do: {{{tag, pid}, :"$1"}, [], [{{tag, :"$1"}}]}

    case started?() && :ets.select(table(), match) do
      [scope] -> scope
      _ -> nil
    end
  end

  # The pool's process from here on.

  @doc """
  The registry's state, its table created: `tests`, the watched test processes alive; `results`,
  those ended (`{verdict, failures, duration, runner, %{reported: _, status: _}}`), until forgotten; `kept`, the tests by the
  process that finishes them (`finishing/1`).
  """
  def new do
    :ets.new(table(), [:named_table, :public, :set])
    %{tests: %{}, results: %{}, kept: %{}}
  end

  @doc "A request of this module's functions: `{:reply, reply, state}` or `{:noreply, state}`."
  def handle_call({:watch, pid, runner, marked}, _from, state) do
    if Map.has_key?(state.tests, pid) or Map.has_key?(state.results, pid) do
      {:reply, :ok, state}
    else
      Process.monitor(pid)
      started = System.monotonic_time(:millisecond)

      test = %{
        runner: runner,
        marked: marked,
        passed?: false,
        failures: [],
        teardown: [],
        # ExUnit's verdict and the status as the end of the body decided them (`{:end_of_body, pid,
        # verdict, status}`), `nil` without one (a failed `setup`, a raise under `--breakpoints`).
        end_of_body: nil,
        awaiting: [],
        started: started
      }

      {:reply, :ok, %{state | tests: Map.put(state.tests, pid, test)}}
    end
  end

  def handle_call({:result, pid}, from, state) do
    case state do
      %{results: %{^pid => {verdict, failures, _duration, _runner, _ended}}} -> {:reply, {verdict, failures}, state}
      %{tests: %{^pid => _}} -> {:noreply, update_in(state.tests[pid].awaiting, &[from | &1])}
      _ -> {:reply, {nil, []}, state}
    end
  end

  def handle_call({:ended, pid}, _from, state) do
    case state.results do
      %{^pid => {_verdict, _failures, _duration, _runner, ended}} -> {:reply, ended, state}
      _ -> {:reply, %{}, state}
    end
  end

  def handle_call({:duration, pid}, _from, state) do
    case state.results do
      %{^pid => {_verdict, _failures, duration, _runner, _ended}} -> {:reply, duration, state}
      _ -> {:reply, nil, state}
    end
  end

  # One recorder per test, started here so that two processes of the test can't start two, and
  # none starts after the test's `take/1`.
  def handle_call({:recorder, test_pid}, _from, state) do
    reply =
      case :ets.lookup(table(), {:recorder, test_pid}) do
        [{_key, pid}] ->
          pid

        [] ->
          case :ets.lookup(table(), {:test, test_pid}) do
            [{_key, test}] ->
              {:ok, pid} = GenServer.start(Playwright.Test.Recorder, test)
              :ets.insert(table(), {{:recorder, test_pid}, pid})
              pid

            [] ->
              nil
          end
      end

    {:reply, reply, state}
  end

  # Without its row (the pool restarted since its registration): `{nil, nil}`.
  def handle_call({:take, test_pid}, _from, state) do
    test = for {_key, test} <- :ets.take(table(), {:test, test_pid}), do: test
    recorder = for {_key, pid} <- :ets.take(table(), {:recorder, test_pid}), do: pid
    {:reply, {List.first(test), List.first(recorder)}, state}
  end

  @doc "The ExUnit runner of the ended test `pid` (`watch/2`'s), `nil` if unknown."
  def runner(state, pid) do
    case state.results do
      %{^pid => {_verdict, _failures, _duration, runner, _ended}} -> runner
      _ -> nil
    end
  end

  @doc "A cast of this module's functions: the state."
  def handle_cast({:forget, pid}, state), do: %{state | results: Map.delete(state.results, pid)}

  def handle_cast({:finishing, test_pid, keeper}, state) do
    Process.monitor(keeper)
    %{state | kept: Map.update(state.kept, keeper, [test_pid], &[test_pid | &1])}
  end

  def handle_cast({:monitor, pid}, state) do
    Process.monitor(pid)
    state
  end

  @doc "`notify/1`'s messages (others are ignored): the state."
  def handle_info({:passed, pid}, state) do
    case state.tests do
      %{^pid => _} -> put_in(state.tests[pid].passed?, true)
      _ -> state
    end
  end

  def handle_info({:end_of_body, pid, verdict, status}, state) do
    case state.tests do
      %{^pid => _} -> put_in(state.tests[pid].end_of_body, {verdict, status})
      _ -> state
    end
  end

  def handle_info({:failed, pid, failure}, state) do
    case state.tests do
      %{^pid => _} -> update_in(state.tests[pid].failures, &(&1 ++ [failure]))
      _ -> state
    end
  end

  # An `on_exit` callback's error fails the test, as upstream's `_failWithError` does in teardown:
  # after its end, or before the pool saw its `DOWN` (`test_ended/4` adds it then). Not once its
  # finish began (`finishing/1`), by when its artifacts went by its result: a later callback's
  # counts as passed. The callbacks run in the finishing process, so theirs come before it.
  def handle_info({:failed_in_teardown, pid, failure}, state) do
    finishing? = Enum.any?(state.kept, fn {_keeper, test_pids} -> pid in test_pids end)

    case state do
      _ when finishing? ->
        state

      %{results: %{^pid => {_verdict, failures, duration, runner, ended}}} ->
        put_in(state.results[pid], {:failed, failures ++ [failure], duration, runner, %{ended | reported: :failed}})

      %{tests: %{^pid => _}} ->
        update_in(state.tests[pid].teardown, &(&1 ++ [failure]))

      _ ->
        state
    end
  end

  def handle_info(_message, state), do: state

  @doc """
  A monitored process exited (a test, a finisher, a module's `setup_all` or an unregistered
  creator of contexts):
  `{ended, state}`, `ended` the `{runner, verdict}` of a watched test (ExUnit's: `reported/1`'s,
  `nil` for another macro's test), `{:finished, [{test_pid,
  runner}]}` of a finisher (`finishing/1`), else `nil`.
  """
  def down(state, pid, reason) do
    :ets.delete(table(), {:unregistered, pid})
    :ets.delete(table(), {:module, pid})

    case pop_in(state.kept[pid]) do
      {nil, state} ->
        case Map.pop(state.tests, pid) do
          {nil, _tests} -> {nil, state}
          {test, tests} -> test_ended(%{state | tests: tests}, pid, test, reason)
        end

      {kept, state} ->
        Enum.each(kept, &forget_finished/1)

        tests = for test_pid <- kept, do: {test_pid, runner(state, test_pid)}
        {{:finished, tests}, %{state | results: Map.drop(state.results, kept)}}
    end
  end

  # The rows of a test whose finish exited.
  defp forget_finished(test_pid) do
    # Its registration, if its finish exited before its `take/1` (ExUnit killed it): the test's
    # group leader (`Playwright.Test.Stdio`) and the recorder stop once it's gone.
    :ets.delete(table(), {:test, test_pid})

    for {_key, recorder} <- :ets.take(table(), {:recorder, test_pid}),
        do: Playwright.Test.Recorder.abandon_async(recorder)

    # Its group leader stops now (it checks for the registration while the test finishes).
    for {_key, stdio} <- :ets.take(table(), {:stdio, test_pid}), do: send(stdio, :finished?)
    :ets.delete(table(), {:info, test_pid})
    # Its attachments (`TestInfo._attach/3`) and steps (`TestInfo.ended/1`) left.
    :ets.match_delete(table(), {{:attachment, test_pid, :_}, :_})
    :ets.delete(table(), {:steps, test_pid})
  end

  defp test_ended(state, pid, test, reason) do
    # Its `Playwright.Test.TestInfo` rows, and the errors its matchers recorded that the end of
    # its body did not take: killed past its timeout, taken down by a linked process, a later
    # `setup` failed, or `--breakpoints` and an error. Upstream reports all of `testInfo.errors`
    # at the test's end: they fail it here, for `error-context.md` and the driver's release.
    # ExUnit reported the test already, without them: its output can't change once the process
    # died.
    errors = TestInfo.ended(pid)

    # So does the unhandled error that interrupted it (`TestInfo._unhandled_error/2`), after the
    # errors recorded before it stopped the test, which ExUnit reported as the exit that carries
    # it. Taken once the test is unregistered: a later one finds the test ended, and is logged.
    interrupt = TestInfo.take_interrupt(pid)

    unhandled =
      case interrupt do
        {_exit_reason, error} -> [error]
        nil -> []
      end

    {verdict, failures} =
      case {errors ++ unhandled, verdict(test, pid, reason, interrupt), test.teardown} do
        {[], result, []} -> result
        {errors, {_verdict, failures}, teardown} -> {:failed, Enum.map(errors, &normalize/1) ++ failures ++ teardown}
      end

    for from <- test.awaiting, do: GenServer.reply(from, {verdict, failures})
    duration = System.monotonic_time(:millisecond) - test.started

    # ExUnit's verdict, as far as the runner knows it: the end of the body's (a test of
    # `Playwright.Test.fail/2` inverts it), if the test then ended as ExUnit ends a test, with no
    # error after it (an `on_exit` callback's, an unhandled one, a kill); without the end of a
    # body, the result's.
    after_body? = reason == :shutdown and errors ++ unhandled == [] and test.teardown == []
    {exunit, status} = test.end_of_body || {nil, nil}
    ended = %{reported: reported(exunit, verdict, after_body?), status: status}

    {{test.runner, pool_verdict(verdict, ended)},
     %{state | results: Map.put(state.results, pid, {verdict, failures, duration, test.runner, ended})}}
  end

  # The pool resets the test's workers by ExUnit's verdict, as upstream stops a worker after
  # `testInfo._isFailure()` (workerMain.ts); `nil` for another macro's test.
  defp pool_verdict(nil, _ended), do: nil
  defp pool_verdict(_verdict, ended), do: ended.reported

  defp reported(nil, verdict, _after_body?), do: if(verdict == :passed, do: :passed, else: :failed)
  defp reported(exunit, _verdict, true), do: exunit
  defp reported(_exunit, _verdict, false), do: :failed

  # ExUnit's runner exits a test's process `:shutdown` after the test and its setup, kills it
  # past its timeout, and a linked process's exit takes it down.
  # The interrupt's exit: its error stands for it.
  defp verdict(test, _pid, reason, {reason, _error}), do: {:failed, test.failures}
  defp verdict(%{passed?: true}, _pid, :shutdown, _interrupt), do: {:passed, []}
  defp verdict(%{marked: false}, _pid, :shutdown, _interrupt), do: {nil, []}
  defp verdict(%{failures: [_ | _] = failures}, _pid, :shutdown, _interrupt), do: {:failed, failures}
  defp verdict(%{marked: failure}, _pid, :shutdown, _interrupt), do: {:failed, [failure]}
  defp verdict(test, _pid, :killed, _interrupt), do: {:failed, test.failures ++ [@killed]}
  defp verdict(test, pid, reason, _interrupt), do: {:failed, test.failures ++ [{{:EXIT, pid}, reason, []}]}

  defp normalize({kind, reason, stacktrace}), do: {kind, Exception.normalize(kind, reason, stacktrace), stacktrace}
end
