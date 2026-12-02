defmodule Playwright.Test.Stdio do
  @moduledoc false
  # Elixir only: the test's stdout (unless `config :playwright, :test, capture_stdout: false`), as
  # upstream's worker captures `process.stdout.write` for the current test
  # (`packages/playwright/src/worker/workerMain.ts`): into its trace
  # (`TestTracing.append_stdio_to_trace/3`, `appendStdioToTrace`) and its result's `stdout`
  # (`Playwright.Test.Report`).
  #
  # A BEAM process writes to its group leader, so the test process gets a group leader of its
  # own: this process, which notes the text of each `put_chars` and forwards every IO request
  # unchanged to the test's former group leader, which replies to the writer itself. So the output
  # is still printed where ExUnit prints it, the processes the test starts (which inherit the
  # group leader) are captured too, and `ExUnit.CaptureIO.capture_io/1` works: it replaces the
  # group leader for its function, then puts this one back.
  #
  # The capture ends once the test has exited and its finish asks for the chunks (`take/1`), as
  # upstream's `_currentTest` stays set through the fixtures' teardown. Not at the test's exit:
  # ExUnit then stops the test's `start_supervised` processes, before its `on_exit` callbacks, and
  # the VM signals the exit to the linked supervisor before the monitoring processes, so what a
  # `terminate/2` prints could come before or after the `:DOWN`. Without a `take/1`, it ends
  # once the process that finishes the test has exited (`abandon/1`: an `on_exit` callback's linked
  # process crashed, as ExUnit runs a test's callbacks in one process), or, if that was before the
  # finish began, the runner.
  #
  # At its end, this process keeps its chunks in its row for `take/1` first, then
  # `Playwright.Test.Stdio.HandBack` gives the processes it still leads back to the former group
  # leader, in passes over the process list until one finds none. Meanwhile this process relays their IO requests
  # (a writer's `:io.request/2` fails once its group leader is gone), and it exits once none is
  # left. Nothing `take/1` waits for depends on a process this one doesn't own: it waits only for
  # this process to handle the test's exit (bounded by `@take_timeout`), not for the passes, so a
  # led process that exits during a pass (`Process.group_leader/2` raises for it, the CI hang) or
  # one that doesn't handle the signals (on OTP 27 and 28 `Process.info/2` and
  # `Process.group_leader/2` don't wait for a suspended process) can't delay or lose the chunks.
  #
  # The processes this one doesn't own, and what each can do:
  #   * the former group leader: each request is sent to it without waiting; on its exit
  #     (monitored) this one keeps its chunks and exits, so the writers get `{:error, :terminated}`
  #     as they would without it, rather than wait for a reply to a lost request; after the capture's
  #     end each relayed request has a monitor of it;
  #   * a led process: given back by `HandBack` (an exited one is skipped); one started by a led
  #     process during a pass is still led, so passes repeat, and requests `@retries` times; past
  #     that this process stays, relaying (a leak, never a hang); a pass that never ends (none
  #     seen) holds every group leader waiting on it, not their tests; one on another node
  #     (`Node.spawn/2`) isn't in the process list and keeps this one as its group leader, which
  #     is gone once this one exits;
  #   * the writer of a request with a callback (`{m, f, a}`): the callback runs in this process,
  #     as it would in the former group leader; one that doesn't return holds this one, `take/1`
  #     then returns `[]` after its timeout;
  #   * the test's recorder: each chunk is cast to it (`Recorder.cast_trace_event/2`).
  #
  # deviation: not captured: stderr (`:standard_error` is the VM's one device, which the tests
  # running at once share), Logger's output, and the output of `setup_all` and `on_exit` callbacks.

  alias Playwright.Test.Pool
  alias Playwright.Test.Recorder
  alias Playwright.Test.Results
  alias Playwright.Test.TestTracing

  # How long `take/1` waits for the group leader to have the chunks and given the led processes
  # back; past it, the chunks it kept, if any.
  @take_timeout 5_000
  # Requests to `HandBack` while processes are still led after its passes (started by a led
  # process meanwhile).
  @retries 10
  @retry_after 100

  @doc "Makes a group leader that captures the stdout of the calling test process."
  def start(test_pid) do
    former = Process.group_leader()
    runner = Pool.parent(test_pid)

    pid =
      spawn(fn ->
        Process.monitor(test_pid)
        runner_ref = runner && Process.monitor(runner)
        former_ref = Process.monitor(former)

        loop(%{
          test_pid: test_pid,
          former: former,
          former_ref: former_ref,
          runner_ref: runner_ref,
          chunks: [],
          exited: false,
          ended: false,
          takers: [],
          helper: nil,
          left: nil,
          retries: @retries,
          relays: %{}
        })
      end)

    :ets.insert(Results.table(), {{:stdio, test_pid}, pid, :running})
    Process.group_leader(test_pid, pid)
    pid
  end

  @doc """
  The stdout chunks of the ended test `test_pid` (binaries, in order), `[]` without a capture.
  Waits for its group leader to have handled the test's exit, at most `timeout` ms.
  """
  def take(test_pid, timeout \\ @take_timeout) do
    key = {:stdio, test_pid}

    case :ets.lookup(Results.table(), key) do
      [{_key, pid, _state}] ->
        ref = Process.monitor(pid, alias: :reply_demonitor)
        send(pid, {:take, ref})

        receive do
          {^ref, :ended} -> :ok
          {:DOWN, ^ref, :process, _pid, _reason} -> :ok
        after
          timeout -> Process.demonitor(ref, [:flush])
        end

        case :ets.take(Results.table(), key) do
          [{_key, _pid, {:done, chunks}}] -> chunks
          _running -> []
        end

      [] ->
        []
    end
  end

  @doc "Ends the capture of the test `test_pid`, whose finish exited before its `take/1`, if it did."
  def abandon(test_pid) do
    for {_key, pid, _state} <- :ets.take(Results.table(), {:stdio, test_pid}), do: send(pid, :abandoned)
    :ok
  end

  defp loop(state) do
    receive do
      {:io_request, from, reply_as, request} when not state.ended ->
        request = evaluate(request)
        state = capture(state, request)
        send(state.former, {:io_request, from, reply_as, request})
        loop(state)

      {:io_request, from, reply_as, request} ->
        ref = Process.monitor(state.former)
        send(state.former, {:io_request, self(), ref, request})
        loop(put_in(state.relays[ref], {from, reply_as}))

      {:io_reply, ref, reply} when is_map_key(state.relays, ref) ->
        Process.demonitor(ref, [:flush])
        {{from, reply_as}, relays} = Map.pop(state.relays, ref)
        send(from, {:io_reply, reply_as, reply})
        loop(%{state | relays: relays})

      {:DOWN, ref, :process, _pid, _reason} when is_map_key(state.relays, ref) ->
        {{from, reply_as}, relays} = Map.pop(state.relays, ref)
        send(from, {:io_reply, reply_as, {:error, :terminated}})
        loop(%{state | relays: relays})

      # The former group leader gone: the chunks so far, and this one exits, so a writer waiting on
      # a request it forwarded (now lost) gets `{:error, :terminated}`, as without the capture.
      {:DOWN, ref, :process, _pid, _reason} when ref == state.former_ref ->
        :ets.update_element(Results.table(), {:stdio, state.test_pid}, {3, {:done, Enum.reverse(state.chunks)}})
        for taker <- state.takers, do: send(taker, {taker, :ended})
        :ok

      {:DOWN, _ref, :process, pid, _reason} when pid == state.test_pid ->
        loop(maybe_end(%{state | exited: true}))

      {:DOWN, ref, :process, _pid, _reason} when ref == state.runner_ref ->
        loop(maybe_end(%{state | runner_ref: nil}))

      :abandoned ->
        loop(maybe_end(%{state | runner_ref: nil}))

      {:take, ref} when state.ended ->
        send(ref, {ref, :ended})
        loop(state)

      {:take, ref} ->
        loop(maybe_end(%{state | takers: [ref | state.takers]}))

      {:given_back, ref, left} when ref == state.helper ->
        Process.demonitor(ref, [:flush])
        loop(retry(%{state | helper: nil, left: left}))

      # `HandBack` crashed (it shouldn't): another one.
      {:DOWN, ref, :process, _pid, _reason} when ref == state.helper ->
        loop(retry(%{state | helper: nil}))

      :retry ->
        loop(start_helper(state))

      _other ->
        loop(state)
    after
      # Ended, every process given back and every request relayed.
      if(state.left == 0 and state.helper == nil and state.relays == %{}, do: 0, else: :infinity) -> :ok
    end
  end

  # The capture's end: the test exited, and its finish asked for the chunks or never will.
  defp maybe_end(%{exited: true, ended: false} = state) when state.takers != [] or state.runner_ref == nil do
    # First the chunks (unless `take/1` gave up on them and took the row already), so `take/1`
    # has them whatever happens next.
    :ets.update_element(Results.table(), {:stdio, state.test_pid}, {3, {:done, Enum.reverse(state.chunks)}})
    for taker <- state.takers, do: send(taker, {taker, :ended})
    start_helper(%{state | ended: true, chunks: [], takers: []})
  end

  defp maybe_end(state), do: state

  # Another helper, unless the last one found none or none is left to start.
  defp retry(%{left: 0} = state), do: state
  defp retry(%{retries: 0} = state), do: state

  defp retry(state) do
    Process.send_after(self(), :retry, @retry_after)
    %{state | retries: state.retries - 1}
  end

  # The led processes given back by `Playwright.Test.Stdio.HandBack`, which reports with this
  # monitor's ref. Its own process, as `Process.group_leader/2` and `Process.info/2` on a process
  # that isn't this one are signals to it: whatever they do, this one keeps relaying.
  defp start_helper(state) do
    %{state | helper: __MODULE__.HandBack.request(self(), state.former)}
  end

  # A `put_chars` request with a callback (`{m, f, a}`) evaluated once, its characters in place of
  # the callback, so the former group leader doesn't evaluate it again; one that fails is forwarded
  # as it is (the former group leader's reply is its error).
  defp evaluate({:put_chars, encoding, m, f, a} = request) do
    case apply(m, f, a) do
      chars when is_list(chars) or is_binary(chars) -> {:put_chars, encoding, chars}
      _other -> request
    end
  catch
    _kind, _reason -> request
  end

  defp evaluate({:put_chars, m, f, a}), do: evaluate({:put_chars, :latin1, m, f, a})
  defp evaluate({:requests, requests}), do: {:requests, Enum.map(requests, &evaluate/1)}
  defp evaluate(request), do: request

  # A `put_chars` request's text: in the trace now, in the result at the capture's end. An error
  # adding it to the trace (the runner stopped) loses the trace event, not the group leader.
  defp capture(state, request) do
    case IO.iodata_to_binary(text(request)) do
      "" ->
        state

      chunk ->
        try do
          TestTracing.append_stdio_to_trace(Recorder.lookup(state.test_pid), "stdout", chunk)
        rescue
          ArgumentError -> :ok
        end

        %{state | chunks: [chunk | state.chunks]}
    end
  end

  defp text({:put_chars, encoding, chars}) when is_list(chars) or is_binary(chars), do: characters(chars, encoding)
  defp text({:put_chars, chars}), do: characters(chars, :latin1)
  defp text({:requests, requests}), do: Enum.map(requests, &text/1)
  defp text(_request), do: []

  defp characters(chars, encoding) do
    case :unicode.characters_to_binary(chars, encoding, :unicode) do
      binary when is_binary(binary) -> binary
      # Not text in that encoding: the bytes as they are.
      _error -> IO.iodata_to_binary(chars)
    end
  rescue
    ArgumentError -> []
  end
end

defmodule Playwright.Test.Stdio.HandBack do
  @moduledoc false
  # Elixir only: gives the processes led by the group leaders of ended tests
  # (`Playwright.Test.Stdio`) back to their former group leaders. One process for the run, so
  # one pass over the process list serves every group leader waiting, and passes don't run at
  # once: 500 tests ending, each with a pass of its own, cost 1–3 ms per test on 18 schedulers,
  # against none here. A group leader waits for passes until one finds none of its processes (at
  # most `@passes`); the requests coming during a pass wait for the next one. Started with the
  # first capture, unsupervised, as `Playwright.Test.Pool` is.
  use GenServer

  @passes 3

  @doc "Asks for the processes `leader` leads to go back to `former`: `{:given_back, ref, left}` to `leader`."
  def request(leader, former) do
    pid =
      case GenServer.start(__MODULE__, nil, name: __MODULE__) do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    ref = Process.monitor(pid)
    GenServer.cast(pid, {:request, leader, ref, former})
    ref
  end

  @doc false
  # Gives the process `pid` back to `former`: nothing to do for one that has exited.
  def give_back(pid, former) do
    Process.group_leader(pid, former)
  rescue
    ArgumentError -> false
  end

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_cast({:request, leader, ref, former}, pending) do
    if pending == %{}, do: send(self(), :pass)
    {:noreply, Map.put(pending, leader, {ref, former, @passes})}
  end

  @impl true
  def handle_info(:pass, pending) do
    found =
      Enum.reduce(Process.list(), %{}, fn pid, found ->
        with {:group_leader, leader} <- Process.info(pid, :group_leader),
             {_ref, former, _passes} <- pending[leader] do
          give_back(pid, former)
          Map.update(found, leader, 1, &(&1 + 1))
        else
          _other -> found
        end
      end)

    pending =
      Enum.reduce(pending, pending, fn {leader, {ref, former, passes}}, pending ->
        case Map.get(found, leader, 0) do
          left when left == 0 or passes == 1 ->
            send(leader, {:given_back, ref, left})
            Map.delete(pending, leader)

          _found ->
            Map.put(pending, leader, {ref, former, passes - 1})
        end
      end)

    # After the requests that came meanwhile.
    if pending != %{}, do: send(self(), :pass)
    {:noreply, pending}
  end
end
