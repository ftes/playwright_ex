defmodule Playwright.Test.FailBreakpointsTest do
  # `Playwright.Test.fail/2` with a recorded (soft) failure at the end of the body, on a fake test
  # registered as `use Playwright.Test`'s setup does: it passes, but fails under `mix test
  # --breakpoints` (ExUnit's `breakpoints` env, which the test macro reads), as the body's raise
  # does there, and past the test's timeout (the recorder closed its contexts), as the body's
  # raise does then. Not async: it sets ExUnit's app env.
  use ExUnit.Case, async: false

  alias Playwright.Test.Pool
  alias Playwright.Test.Results

  defp run_fake_test(options) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        context =
          Map.merge(
            %{
              test_pid: self(),
              module: __MODULE__,
              test: :"test t#{System.unique_integer([:positive])}",
              file: __ENV__.file,
              line: 1,
              "playwright.test": :marked
            },
            Map.new(Playwright.Test.fail())
          )

        Playwright.Test.__register__(context)

        # The recorder's test timeout: it closes the test's contexts (none here).
        if options[:timed_out] do
          recorder = Results.recorder(self())
          send(recorder, :test_timeout)
          :sys.get_state(recorder)
        end

        test_info = Playwright.Test.TestInfo.current()
        Playwright.Test.TestInfo._fail_with_error(test_info, {:error, %RuntimeError{message: "soft"}, []})
        previous = Application.fetch_env(:ex_unit, :breakpoints)

        result =
          try do
            Application.put_env(:ex_unit, :breakpoints, !!options[:breakpoints])
            Playwright.Test.__passed__()
          rescue
            error -> {:raised, error}
          after
            case previous do
              {:ok, value} -> Application.put_env(:ex_unit, :breakpoints, value)
              :error -> Application.delete_env(:ex_unit, :breakpoints)
            end
          end

        send(parent, {:result, result})
      end)

    on_exit(fn -> Pool.release(pid) end)
    assert_receive {:result, result}
    assert_receive {:DOWN, ^ref, :process, _, _}
    result
  end

  test "a recorded failure of an expected failure passes, under --breakpoints it fails" do
    assert run_fake_test([]) == :ok
    assert {:raised, %RuntimeError{message: "soft"}} = run_fake_test(breakpoints: true)
  end

  test "a recorded failure of an expected failure past the test's timeout fails" do
    assert {:raised, %RuntimeError{message: "soft"}} = run_fake_test(timed_out: true)
  end

  # A timeout after the end of the body can't come: `Recorder.settle/1` cancels the recorder's
  # timer, so the status decided there is final.
  test "the end of the body settles the recorder's timeout" do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        context = %{
          test_pid: self(),
          module: __MODULE__,
          test: :"test t#{System.unique_integer([:positive])}",
          file: __ENV__.file,
          line: 1,
          timeout: 60_000,
          "playwright.test": :marked
        }

        Playwright.Test.__register__(context)
        recorder = Results.recorder(self())
        %{timer: timer} = :sys.get_state(recorder)
        settled = Playwright.Test.Recorder.settle(recorder)
        # The timer is cancelled (no timer of it left to fire); its message, if sent, is stale (the
        # next test).
        send(parent, {:result, settled, Process.read_timer(timer), :sys.get_state(recorder).timer})
      end)

    on_exit(fn -> Pool.release(pid) end)
    assert_receive {:result, false, false, nil}, 5000
    assert_receive {:DOWN, ^ref, :process, _, _}
  end

  # `Playwright.Test.__end_of_body__/5`, the one decision at the end of the body: body × timeout
  # (none, before the end of the body, in its screenshots) × expected status × `--breakpoints`
  # to the status (the first failure's, as upstream's `_failWithError`), ExUnit's verdict
  # (`exunit`) and whether the timeout's error is added. The screenshots go by the row without a
  # timeout in them.
  @end_of_body [
    # {body, timeout, expected, breakpoints?} => {status, exunit, timeout_error}
    {{:passed, :none, :passed, false}, {:passed, :passed, false}},
    {{:passed, :none, :failed, false}, {:passed, :failed, false}},
    {{:failed, :none, :passed, false}, {:failed, :failed, false}},
    {{:failed, :none, :failed, false}, {:failed, :passed, false}},
    {{:failed, :none, :failed, true}, {:failed, :failed, false}},
    {{:passed, :none, :failed, true}, {:passed, :failed, false}},
    {{:passed, :interrupted, :passed, false}, {:timed_out, :failed, true}},
    {{:passed, :interrupted, :failed, false}, {:timed_out, :failed, true}},
    {{:failed, :interrupted, :passed, false}, {:timed_out, :failed, false}},
    {{:failed, :interrupted, :failed, false}, {:timed_out, :failed, false}},
    {{:passed, :in_screenshots, :passed, false}, {:timed_out, :failed, true}},
    {{:passed, :in_screenshots, :failed, false}, {:timed_out, :failed, true}},
    {{:failed, :in_screenshots, :passed, false}, {:failed, :failed, true}},
    {{:failed, :in_screenshots, :failed, false}, {:failed, :passed, true}},
    {{:failed, :in_screenshots, :failed, true}, {:failed, :failed, true}}
  ]

  test "the end of the body's decision" do
    for {{body, timeout, expected, breakpoints?} = row, {status, exunit, timeout_error}} <- @end_of_body do
      decision =
        Playwright.Test.__end_of_body__(
          body,
          timeout == :interrupted,
          timeout == :in_screenshots,
          expected,
          breakpoints?
        )

      assert {decision.status, decision.exunit, decision.timeout_error} == {status, exunit, timeout_error},
             "row #{inspect(row)}"
    end
  end

  # A fake test with a recorder whose timer is armed (a timeout tag), in a process of its own;
  # runs `fun` with the recorder there.
  defp with_recorder(fun) do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        context = %{
          test_pid: self(),
          module: __MODULE__,
          test: :"test t#{System.unique_integer([:positive])}",
          file: __ENV__.file,
          line: 1,
          timeout: 60_000,
          "playwright.test": :marked
        }

        Playwright.Test.__register__(context)
        send(parent, {:result, fun.(Results.recorder(self()))})
      end)

    on_exit(fn -> Pool.release(pid) end)
    assert_receive {:result, result}, 5000
    assert_receive {:DOWN, ^ref, :process, _, _}
    result
  end

  test "a timer that can't be cancelled has fired: settled as a timeout" do
    result =
      with_recorder(fn recorder ->
        # The timer fired, its message not handled yet: `cancel_timer` finds none.
        fired = Process.send_after(self(), :elsewhere, 0)
        assert_receive :elsewhere
        :sys.replace_state(recorder, &%{&1 | timer: fired})
        {Playwright.Test.Recorder.settle(recorder), Playwright.Test.Recorder.timed_out?(recorder)}
      end)

    assert result == {true, true}
  end

  test "the timer's message after the settling is stale" do
    result =
      with_recorder(fn recorder ->
        %{timer_tag: tag} = :sys.get_state(recorder)
        false = Playwright.Test.Recorder.settle(recorder)
        send(recorder, {:test_timeout, tag})
        Playwright.Test.Recorder.timed_out?(recorder)
      end)

    assert result == false
  end

  test "the breakpoints setting is restored" do
    previous = Application.fetch_env(:ex_unit, :breakpoints)
    Application.put_env(:ex_unit, :breakpoints, true)

    try do
      run_fake_test([])
      assert Application.fetch_env(:ex_unit, :breakpoints) == {:ok, true}
    after
      case previous do
        {:ok, value} -> Application.put_env(:ex_unit, :breakpoints, value)
        :error -> Application.delete_env(:ex_unit, :breakpoints)
      end
    end
  end
end
