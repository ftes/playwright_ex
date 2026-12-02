defmodule Playwright.Test.StdioTest do
  # `Playwright.Test.Stdio`, the test's group leader (`capture_stdout`, on by default): a `put_chars`
  # request's text captured and written, a callback (`{m, f, a}`) evaluated once, and at the
  # test's end the processes it leads given back to the former group leader.
  use ExUnit.Case, async: true

  alias Playwright.Test.Results
  alias Playwright.Test.Stdio

  # Runs `fun` in a "test" process whose former group leader is a `StringIO`, then takes its
  # chunks after it exited (and after `before_take`), as `Playwright.Test`'s finish does: the
  # chunks, what the `StringIO` got, and `fun`'s result.
  defp with_stdio(fun, former \\ :string_io, before_take \\ fn -> :ok end) do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("")
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        if former == :string_io, do: Process.group_leader(self(), string_io)
        Stdio.start(self())
        send(parent, {:result, fun.()})
      end)

    assert_receive {:result, result}, 5000
    assert_receive {:DOWN, ^ref, :process, _, _}
    before_take.()
    {Stdio.take(pid), StringIO.contents(string_io) |> elem(1), result}
  end

  def next(counter) do
    :counters.add(counter, 1, 1)
    Integer.to_string(:counters.get(counter, 1))
  end

  def fail, do: raise("no text")

  test "a callback is evaluated once, its text captured and written" do
    counter = :counters.new(1, [])

    {chunks, written, reply} =
      with_stdio(fn -> :io.request(Process.group_leader(), {:put_chars, :unicode, __MODULE__, :next, [counter]}) end)

    assert reply == :ok
    assert chunks == ["1"]
    assert written == "1"
    assert :counters.get(counter, 1) == 1
  end

  # The runner's group leader (OTP's `group`) as the former one: it evaluates the callback, and its
  # error is the reply.
  test "a failing callback is forwarded as it is: the former group leader's error is the reply" do
    {chunks, _written, reply} =
      with_stdio(fn -> :io.request(Process.group_leader(), {:put_chars, :unicode, __MODULE__, :fail, []}) end, :runner)

    assert {:error, _} = reply
    assert chunks == []
  end

  # A process the test started that outlives it (an unlinked `Agent`) goes back to the former group
  # leader, and the group leader exits.
  test "a surviving process goes back to the former group leader, and the group leader exits" do
    {chunks, _written, {stdio, agent}} =
      with_stdio(fn ->
        IO.write("before")
        {:ok, agent} = Agent.start(fn -> nil end)
        {Process.group_leader(), agent}
      end)

    ref = Process.monitor(stdio)
    assert_receive {:DOWN, ^ref, :process, _, _}, 5000
    assert chunks == ["before"]
    assert {:group_leader, former} = Process.info(agent, :group_leader)
    assert former != stdio
    assert Agent.get(agent, fn _ -> IO.write("late") end) == :ok
    Agent.stop(agent)
  end

  # As ExUnit stops a `start_supervised` process: after the test process's exit, before the
  # `on_exit` callbacks, the first of which takes the chunks.
  test "what a linked process prints at the test's exit is captured" do
    parent = self()

    {chunks, written, _result} =
      with_stdio(
        fn ->
          test_pid = self()

          spawn_link(fn ->
            Process.flag(:trap_exit, true)
            send(test_pid, :trapping)
            receive(do: ({:EXIT, ^test_pid, _reason} -> IO.write("teardown")))
            send(parent, :written)
          end)

          receive(do: (:trapping -> IO.write("before ")))
        end,
        :string_io,
        fn -> assert_receive :written, 5000 end
      )

    assert chunks == ["before ", "teardown"]
    assert written == "before teardown"
  end

  # The process that finishes the test is killed before its `take/1`, the runner (here the test)
  # lives on: the capture ends, a surviving process goes back to the former group leader.
  test "the finisher's exit ends the capture without a take/1" do
    {:ok, former} = StringIO.open("")
    {test_pid, stdio, agent} = exited_test(former)
    ref = Process.monitor(stdio)
    parent = self()

    finisher =
      spawn(fn ->
        Results.finishing(test_pid)
        send(parent, :finishing)
        receive(do: (:never -> :ok))
      end)

    assert_receive :finishing, 5000
    refute_received {:DOWN, ^ref, :process, _, _}
    Process.exit(finisher, :kill)
    assert_receive {:DOWN, ^ref, :process, _, _}, 5000
    assert Process.info(agent, :group_leader) == {:group_leader, former}
    assert Stdio.take(test_pid) == []
    Agent.stop(agent)
  end

  # Killed before its finish began: the capture ends with the runner.
  test "the runner's exit ends the capture without a take/1" do
    {:ok, former} = StringIO.open("")
    parent = self()

    {runner, _ref} =
      spawn_monitor(fn ->
        send(parent, {:exited, exited_test(former)})
        receive(do: (:never -> :ok))
      end)

    assert_receive {:exited, {test_pid, stdio, agent}}, 5000
    ref = Process.monitor(stdio)
    Process.exit(runner, :kill)
    assert_receive {:DOWN, ^ref, :process, _, _}, 5000
    assert Process.info(agent, :group_leader) == {:group_leader, former}
    assert Stdio.take(test_pid) == ["before"]
    Agent.stop(agent)
  end

  # A "test" process of the calling runner that exited, its chunks not taken: its pid, its group
  # leader and an agent it started that outlives it.
  defp exited_test(former) do
    Playwright.Test.Pool.ensure_started()
    runner = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), former)
        stdio = Stdio.start(self())
        IO.write("before")
        {:ok, agent} = Agent.start(fn -> nil end)
        send(runner, {:started, stdio, agent})
      end)

    assert_receive {:started, stdio, agent}, 5000
    assert_receive {:DOWN, ^ref, :process, _, _}
    {pid, stdio, agent}
  end

  # The CI hang: a process the test linked exits with it, between the pass's `Process.info/2` and
  # its `Process.group_leader/2`, which then raises. Giving back an exited process does nothing.
  test "giving back a process that has exited does nothing" do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Stdio.HandBack.give_back(pid, Process.group_leader()) == false
  end

  # The CI hang's effect: the group leader gone without its chunks, `take/1` monitored it again and
  # again. Now it returns.
  test "take/1 returns [] when the group leader died before the test's end" do
    assert {[], _written, _stdio} =
             with_stdio(fn ->
               stdio = Process.group_leader()
               ref = Process.monitor(stdio)
               Process.exit(stdio, :kill)
               assert_receive {:DOWN, ^ref, :process, _, _}
               stdio
             end)
  end

  # A group leader that never handles the test's end: `take/1` gives up after its timeout.
  test "take/1 returns [] past its timeout when the group leader doesn't answer" do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("")
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), string_io)
        stdio = Stdio.start(self())
        IO.write("lost")
        # Suspended by the test's process: a suspension ends with its suspender.
        send(parent, {:suspend, self(), stdio})
        receive(do: (:suspended -> :ok))
      end)

    assert_receive {:suspend, ^pid, stdio}
    true = :erlang.suspend_process(stdio)
    send(pid, :suspended)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Stdio.take(pid, 0) == []
    assert :ets.lookup(Playwright.Test.Results.table(), {:stdio, pid}) == []
    :erlang.resume_process(stdio)
    # The row taken, its late chunks are dropped.
    sref = Process.monitor(stdio)
    assert_receive {:DOWN, ^sref, :process, _, _}, 5000
    assert :ets.lookup(Playwright.Test.Results.table(), {:stdio, pid}) == []
  end

  # Requests other than `put_chars` go to the former group leader as they are: `IO.gets/1` and
  # `IO.read/2` read from it (as `IEx.pry/0` does), and a prompt isn't stdout.
  test "IO.gets/1 and IO.read/2 read from the former group leader, its prompt not captured" do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("typed\nmore\n", capture_prompt: true)
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), string_io)
        Stdio.start(self())
        send(parent, {:read, IO.gets("prompt> "), IO.read(:line)})
      end)

    assert_receive {:read, "typed\n", "more\n"}
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Stdio.take(pid) == []
    assert StringIO.contents(string_io) == {"", "prompt> "}
  end

  # The former group leader exits: the group leader exits too, so a writer gets
  # `{:error, :terminated}` rather than wait for a reply to a request the former one never got.
  test "the former group leader's exit ends the capture, with its chunks so far" do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("")
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), string_io)
        stdio = Stdio.start(self())
        IO.write("before")
        sref = Process.monitor(stdio)
        send(parent, :close)
        receive(do: ({:DOWN, ^sref, :process, _, _} -> :ok))
        send(parent, {:reply, :io.request(stdio, {:put_chars, :unicode, "after"})})
      end)

    assert_receive :close
    StringIO.close(string_io)
    assert_receive {:reply, {:error, :terminated}}
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Stdio.take(pid) == ["before"]
  end

  # A suspended process doesn't handle signals, but `Process.info/2` and `Process.group_leader/2`
  # on it don't wait for it (OTP 27 and 28): it's given back, and the chunks come.
  test "a led process suspended at the test's end is given back" do
    Playwright.Test.Pool.ensure_started()
    {:ok, string_io} = StringIO.open("")
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Process.group_leader(self(), string_io)
        stdio = Stdio.start(self())
        IO.write("before")
        sleeper = spawn(fn -> receive(do: (:never -> :ok)) end)
        # Suspended by the test's process: a suspension ends with its suspender.
        send(parent, {:suspend, self(), stdio, sleeper})
        receive(do: (:suspended -> :ok))
      end)

    assert_receive {:suspend, ^pid, stdio, sleeper}
    true = :erlang.suspend_process(sleeper)
    send(pid, :suspended)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Stdio.take(pid) == ["before"]
    # Given back after `take/1`: the group leader exits once none is left.
    sref = Process.monitor(stdio)
    assert_receive {:DOWN, ^sref, :process, _, _}, 5000
    assert {:group_leader, former} = Process.info(sleeper, :group_leader)
    assert former != stdio
    true = :erlang.resume_process(sleeper)
    Process.exit(sleeper, :kill)
  end
end

defmodule Playwright.Test.StdioOffTest do
  # `config :playwright, :test, capture_stdout: false`: no group leader is started, the test's is
  # ExUnit's. Not async: it sets the config.
  use ExUnit.Case, async: false

  setup_all do
    config = Application.get_env(:playwright, :test, [])
    Application.put_env(:playwright, :test, Keyword.put(config, :capture_stdout, false))
    on_exit(fn -> Application.put_env(:playwright, :test, config) end)
  end

  use Playwright.Test

  test "nothing is started with capture_stdout: false", %{test_pid: test_pid} do
    assert :ets.lookup(Playwright.Test.Results.table(), {:stdio, test_pid}) == []
  end
end
