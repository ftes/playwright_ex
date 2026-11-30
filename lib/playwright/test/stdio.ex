defmodule Playwright.Test.Stdio do
  @moduledoc false
  # Elixir only: the test's stdout, as upstream's worker captures `process.stdout.write` for the
  # current test (`packages/playwright/src/worker/workerMain.ts`): into its trace
  # (`TestTracing.append_stdio_to_trace/3`, `appendStdioToTrace`) and its result's `stdout`
  # (`Playwright.Test.JSONFormatter`, the dispatcher's `result.stdout.push(chunk)`).
  #
  # A BEAM process writes to its group leader, so the test process gets a group leader of its
  # own: this process, which forwards every IO request unchanged to the test's former group
  # leader, which replies to the writer itself (the IO protocol's `from`), and notes the text of
  # each `put_chars` first. So the output stays where ExUnit sends it, and processes the test
  # starts, which inherit the group leader, are captured too. `ExUnit.CaptureIO.capture_io/1`
  # still works: it replaces the group leader for its function, then puts this one back.
  # `capture_log` goes through Logger, not the group leader.
  #
  # A process the test started may outlive it (an unlinked `Agent`, a `GenServer.start`) with
  # this group leader. At the test's end (`take/1`, or the test's exit without one) this process
  # gives every live process it leads back to the former group leader, forwards what is left in
  # its mailbox (each reply awaited), and exits, unless a process the test started is led by a
  # temporary group leader (inside `capture_io/1`, which puts this one back when it returns): it
  # stays that process's group leader, and waits for it to exit, without polling (`stop/1`).
  #
  # Not captured: stderr (`IO.puts(:stderr, ...)` writes to `:standard_error`, the VM's one device,
  # which tests running at once share, so a write can't be told to belong to a test), Logger's
  # output, and the output of the test's `setup_all` and `on_exit` callbacks (their own processes).

  alias Playwright.Test.Recorder
  alias Playwright.Test.Results
  alias Playwright.Test.TestTracing

  # Between the test's exit and its finish (`take/1`): whether it is still finishing.
  @rescan_ms 100

  @doc """
  Makes a group leader that captures the stdout of the test `test_pid` (the calling process) and
  sets it as the caller's.
  """
  def start(test_pid) do
    former = Process.group_leader()
    pid = spawn(fn -> init(test_pid, former) end)
    :ets.insert(Results.table(), {{:stdio, test_pid}, pid})
    Process.group_leader(test_pid, pid)
    pid
  end

  @doc """
  The stdout chunks captured for the test `test_pid` (binaries, in order), and the end of its
  capture: `[]` without one.
  """
  def take(test_pid) do
    case Results.started?() && :ets.take(Results.table(), {:stdio, test_pid}) do
      [{_key, pid}] -> call(pid, :take)
      _ -> []
    end
  end

  defp call(pid, request) do
    ref = Process.monitor(pid)
    send(pid, {__MODULE__, self(), ref, request})

    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        reply

      {:DOWN, ^ref, :process, _pid, _reason} ->
        []
    end
  end

  defp init(test_pid, former) do
    Process.monitor(test_pid)
    loop(%{test_pid: test_pid, former: former, chunks: [], ended: false, waiting: MapSet.new()})
  end

  defp loop(state) do
    receive do
      {:io_request, from, reply_as, request} ->
        state =
          case normalize(request) do
            {:ok, request} ->
              state = if state.ended, do: state, else: capture(state, request)
              send(state.former, {:io_request, from, reply_as, request})
              state

            {:error, reply, done} ->
              # The requests of a batch before the failing one are written (their reply is the
              # former group leader's to this process, dropped), then the error is the reply.
              state = if done && !state.ended, do: capture(state, done), else: state
              if done, do: send(state.former, {:io_request, self(), make_ref(), done})
              send(from, {:io_reply, reply_as, reply})
              state
          end

        loop(state)

      {__MODULE__, from, ref, :take} ->
        send(from, {ref, Enum.reverse(state.chunks)})
        stop(%{state | chunks: []})

      # The test's exit: its finish (`take/1`) follows, unless ExUnit killed it, or the test wasn't
      # finished (its registration gone): then stop here, once it is no longer finishing.
      {:DOWN, _ref, :process, pid, _reason} when pid == state.test_pid ->
        Process.send_after(self(), :finished?, @rescan_ms)
        loop(state)

      :finished? ->
        if Recorder.registration(state.test_pid) || Results.finished?([state.test_pid]) do
          Process.send_after(self(), :finished?, @rescan_ms)
          loop(state)
        else
          :ets.delete(Results.table(), {:stdio, state.test_pid})
          stop(state)
        end

      _other ->
        loop(state)
    end
  end

  # A `put_chars` request's text: in the trace now, in the result at the test's end.
  defp capture(state, request) do
    case text(request) do
      chunks when chunks != [] ->
        chunk = IO.iodata_to_binary(chunks)
        TestTracing.append_stdio_to_trace(Recorder.lookup(state.test_pid), "stdout", chunk)
        %{state | chunks: [chunk | state.chunks]}

      [] ->
        state
    end
  end

  # A request whose `put_chars` take a callback (`{m, f, a}`), evaluated once here: `{:ok,
  # request}` with its characters in place of the callback, so the former group leader doesn't
  # evaluate it again, or `{:error, reply, done}` when it fails (raises, throws, exits or returns
  # no characters), `reply` the IO protocol's error reply, as OTP's `group.erl` gives (`{error,
  # F}`). Of `requests`, as `group.erl`'s `putc_requests`: those before a failing one are done
  # (`done`, `{:requests, those}`, else `nil`), those after it aren't.
  defp normalize({:put_chars, encoding, m, f, a}), do: evaluate(encoding, m, f, a)
  defp normalize({:put_chars, m, f, a}), do: evaluate(:latin1, m, f, a)

  defp normalize({:requests, requests}) do
    Enum.reduce_while(requests, {:ok, []}, fn request, {:ok, done} ->
      case normalize(request) do
        {:ok, request} -> {:cont, {:ok, done ++ [request]}}
        {:error, reply, nil} -> {:halt, {:error, reply, if(done != [], do: {:requests, done})}}
        {:error, reply, more} -> {:halt, {:error, reply, {:requests, done ++ [more]}}}
      end
    end)
    |> case do
      {:ok, requests} -> {:ok, {:requests, requests}}
      error -> error
    end
  end

  defp normalize(request), do: {:ok, request}

  defp evaluate(encoding, m, f, a) do
    case apply(m, f, a) do
      chars when is_list(chars) or is_binary(chars) -> {:ok, {:put_chars, encoding, chars}}
      _other -> {:error, {:error, f}, nil}
    end
  catch
    _kind, _reason -> {:error, {:error, f}, nil}
  end

  # The text of an IO request (`normalize/1`'s): `put_chars`, and of each of `requests`; `[]`
  # for the rest.
  defp text({:put_chars, encoding, chars}), do: characters(chars, encoding)
  defp text({:put_chars, chars}), do: characters(chars, :latin1)
  defp text({:requests, requests}), do: Enum.flat_map(requests, &text/1)
  defp text(_request), do: []

  defp characters(chars, encoding) do
    case :unicode.characters_to_binary(chars, encoding, :unicode) do
      binary when is_binary(binary) -> [binary]
      # Not text in that encoding: the bytes as they are.
      _error -> [IO.iodata_to_binary(chars)]
    end
  rescue
    ArgumentError -> []
  end

  # The test's end: the processes this one leads go back to the former group leader, scan after
  # scan until it leads none (a child they started meanwhile inherited this one). A process the
  # test started that a temporary group leader leads (inside `capture_io/1`, which puts this one
  # back when it returns) is waited for: this one stays its group leader, as moving it back as it
  # writes would race its request, until it exits (a monitor, no timer). Then `finish/1`.
  defp stop(state) do
    state = %{state | ended: true}
    {led, pending} = scan(state)

    if led != [] do
      for pid <- led, do: Process.group_leader(pid, state.former)
      reset_led(state)
    end

    case pending do
      [] ->
        finish(state)

      pending ->
        for pid <- pending, do: Process.monitor(pid)
        waiting(%{state | waiting: MapSet.new(pending)})
    end
  end

  defp reset_led(state) do
    case led(self()) do
      [] ->
        :ok

      pids ->
        for pid <- pids, do: Process.group_leader(pid, state.former)
        reset_led(state)
    end
  end

  # Forwards what comes until the processes waited for exited.
  defp waiting(state) do
    receive do
      {:io_request, _from, _reply_as, _request} = message ->
        send(state.former, message)
        waiting(state)

      {__MODULE__, from, ref, :take} ->
        send(from, {ref, []})
        waiting(state)

      {:DOWN, _ref, :process, pid, _reason} ->
        waiting = MapSet.delete(state.waiting, pid)
        if MapSet.size(waiting) == 0, do: finish(state), else: waiting(%{state | waiting: waiting})

      _other ->
        waiting(state)
    end
  end

  # The processes it still leads (their children) go back, and the requests left are relayed: each
  # reply awaited, as a writer's `:io.request/2` fails once its group leader is gone.
  defp finish(state) do
    reset_led(state)
    drain(state)
  end

  defp drain(state) do
    receive do
      {:io_request, from, reply_as, request} ->
        ref = Process.monitor(state.former)
        send(state.former, {:io_request, self(), ref, request})

        receive do
          {:io_reply, ^ref, reply} ->
            Process.demonitor(ref, [:flush])
            send(from, {:io_reply, reply_as, reply})

          {:DOWN, ^ref, :process, _pid, _reason} ->
            send(from, {:io_reply, reply_as, {:error, :terminated}})
        end

        drain(state)
    after
      0 -> :ok
    end
  end

  # One pass over the process list: `{led, pending}`, the processes this one leads, and those to
  # wait for: the live processes the test or its processes started (`$ancestors`, `$callers`; not
  # a raw `spawn/1`'s) led by neither this one nor the former group leader. Only the latter's
  # dictionaries are read. About 6 ms in a VM of 10,000 processes.
  defp scan(state), do: Enum.reduce(Process.list() -- [self()], {[], []}, &classify(&1, &2, state))

  defp classify(pid, {led, pending} = acc, state) do
    case Process.info(pid, :group_leader) do
      {:group_leader, leader} when leader == self() -> {[pid | led], pending}
      {:group_leader, leader} when leader == state.former -> acc
      {:group_leader, _temporary} -> if started_by?(pid, state.test_pid), do: {led, [pid | pending]}, else: acc
      nil -> acc
    end
  end

  defp started_by?(pid, test_pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dictionary} ->
        test_pid in (dictionary[:"$ancestors"] || []) or test_pid in (dictionary[:"$callers"] || [])

      nil ->
        false
    end
  end

  defp led(leader) do
    for pid <- Process.list(), pid != leader, Process.info(pid, :group_leader) == {:group_leader, leader}, do: pid
  end
end
