defmodule Playwright.Test.StdioTest do
  # `Playwright.Test.Stdio`, the test's group leader: a `put_chars` request with a callback
  # (`{m, f, a}`) is evaluated once, its text captured and written; a callback that throws gets
  # the IO protocol's error reply and leaves the group leader running.
  use ExUnit.Case, async: true

  alias Playwright.Test.Stdio

  # Runs `fun` in a process whose former group leader is a `StringIO`: the captured chunks, what
  # the `StringIO` got, and `fun`'s result.
  defp with_stdio(fun) do
    Playwright.Test.Pool.ensure_started()

    Task.async(fn ->
      {:ok, string_io} = StringIO.open("")
      Process.group_leader(self(), string_io)
      Stdio.start(self())
      result = fun.()
      chunks = Stdio.take(self())
      {chunks, StringIO.contents(string_io) |> elem(1), result}
    end)
    |> Task.await()
  end

  def next(counter) do
    :counters.add(counter, 1, 1)
    Integer.to_string(:counters.get(counter, 1))
  end

  # ExUnit kills the test's finish (`__finish__/2`, its first `on_exit`) before its `take/1`: the
  # pool forgets the test's registration as the finisher exits, so the group leader stops, its row
  # gone (it scans while the test is registered), and its recorder is stopped.
  test "a finish killed before its take stops the group leader" do
    parent = self()

    {test_pid, ref} =
      spawn_monitor(fn ->
        Playwright.Test.__register__(%{
          test_pid: self(),
          module: __MODULE__,
          test: :"test t#{System.unique_integer([:positive])}",
          file: __ENV__.file,
          line: 1,
          timeout: 60_000,
          "playwright.test": :marked
        })

        # As `use Playwright.Test`'s setup; its recorder started.
        recorder = Playwright.Test.Results.recorder(self())
        send(parent, {:stdio, Stdio.start(self()), recorder, :sys.get_state(recorder).opts.tmp})
      end)

    assert_receive {:stdio, stdio, recorder, tmp}, 5000
    recorder_ref = Process.monitor(recorder)
    assert_receive {:DOWN, ^ref, :process, _, _}
    on_exit(fn -> Playwright.Test.Pool.release(test_pid) end)
    stdio_ref = Process.monitor(stdio)

    # The finisher: noted, then killed before its `take/1`.
    {finisher, finisher_ref} =
      spawn_monitor(fn ->
        Playwright.Test.Results.finishing(test_pid)
        Process.sleep(:infinity)
      end)

    # Its `finishing/1` cast is handled before the pool sees its exit.
    :sys.get_state(Playwright.Test.Pool)
    Process.exit(finisher, :kill)
    assert_receive {:DOWN, ^finisher_ref, :process, _, :killed}

    assert_receive {:DOWN, ^stdio_ref, :process, _, _}, 5000
    assert Playwright.Test.Recorder.registration(test_pid) == nil
    # Its recorder stopped, not killed: its temporary files are gone.
    assert_receive {:DOWN, ^recorder_ref, :process, _, :normal}, 5000
    refute File.exists?(tmp)
    assert :ets.lookup(Playwright.Test.Results.table(), {:stdio, test_pid}) == []
  end

  # A process the test started (an `Agent`) is inside `capture_io/1` as the test ends: its group
  # leader is `capture_io`'s for now, and becomes this one again when `capture_io` returns. This
  # one keeps forwarding until such a process exits, so the later write reaches the former group
  # leader, not a dead one.
  test "a surviving process inside capture_io at the test's end keeps a live group leader" do
    Playwright.Test.Pool.ensure_started()
    parent = self()
    {:ok, string_io} = StringIO.open("")

    test =
      Task.async(fn ->
        Process.group_leader(self(), string_io)
        stdio = Stdio.start(self())
        {:ok, agent} = Agent.start(fn -> nil end)

        Agent.cast(agent, fn state ->
          ExUnit.CaptureIO.capture_io(fn ->
            send(parent, :inside)
            receive(do: (:go -> :ok))
          end)

          IO.write("late")
          send(parent, :written)
          state
        end)

        receive(do: (:inside -> :ok))
        Stdio.take(self())
        {stdio, agent}
      end)

    # The test's process gets `:inside` first: forwarded to it.
    receive(do: (:inside -> send(test.pid, :inside)))
    {stdio, agent} = Task.await(test)
    ref = Process.monitor(stdio)

    # A request it answers once the test's exit is handled (or its exit).
    send(stdio, {Stdio, self(), make_ref(), :take})
    assert_receive {_ref, []}, 5000
    refute_received {:DOWN, ^ref, :process, _, _}

    send(agent, :go)
    assert_receive :written, 5000
    assert StringIO.contents(string_io) |> elem(1) =~ "late"
    Agent.stop(agent)
    assert_receive {:DOWN, ^ref, :process, _, _}, 5000
  end

  # A process the test started that outlives it (an unlinked `Agent`) goes back to the former group
  # leader at the test's end, and this one exits: it doesn't wait for that process.
  test "a surviving process goes back to the former group leader, and the group leader exits" do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("")

    {stdio, agent} =
      Task.async(fn ->
        Process.group_leader(self(), string_io)
        stdio = Stdio.start(self())
        {:ok, agent} = Agent.start(fn -> nil end)
        Stdio.take(self())
        {stdio, agent}
      end)
      |> Task.await()

    ref = Process.monitor(stdio)
    assert_receive {:DOWN, ^ref, :process, _, _}, 5000
    assert Process.alive?(agent)
    assert Process.info(agent, :group_leader) == {:group_leader, string_io}
    Agent.stop(agent)
  end

  test "a callback is evaluated once, its text captured and written" do
    counter = :counters.new(1, [])

    {chunks, written, reply} =
      with_stdio(fn ->
        :io.request(Process.group_leader(), {:put_chars, :unicode, __MODULE__, :next, [counter]})
      end)

    assert reply == :ok
    assert chunks == ["1"]
    assert written == "1"
    assert :counters.get(counter, 1) == 1
  end

  test "a callback in requests too" do
    counter = :counters.new(1, [])

    {chunks, written, _reply} =
      with_stdio(fn ->
        :io.request(
          Process.group_leader(),
          {:requests, [{:put_chars, :unicode, "a"}, {:put_chars, __MODULE__, :next, [counter]}]}
        )
      end)

    assert chunks == ["a1"]
    assert written == "a1"
    assert :counters.get(counter, 1) == 1
  end

  test "a failing callback in requests: the requests before it are written, then the error" do
    {chunks, written, reply} =
      with_stdio(fn ->
        requests = [
          {:put_chars, :unicode, "prefix"},
          {:put_chars, :unicode, :erlang, :throw, [:bad]},
          {:put_chars, :unicode, "never"}
        ]

        reply = :io.request(Process.group_leader(), {:requests, requests})
        IO.write("after")
        reply
      end)

    assert reply == {:error, :throw}
    assert written == "prefixafter"
    assert chunks == ["prefix", "after"]
  end

  test "a callback that throws gets an error reply, and the group leader keeps going" do
    {chunks, written, reply} =
      with_stdio(fn ->
        reply = :io.request(Process.group_leader(), {:put_chars, :unicode, :erlang, :throw, [:bad]})
        IO.write("after")
        reply
      end)

    assert reply == {:error, :throw}
    assert chunks == ["after"]
    assert written == "after"
  end
end
