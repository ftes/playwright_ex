# The child BEAM of `Playwright.Test.EndToEndTest`: a suite on `Playwright.Test`, run as
# `mix test` runs one (`ExUnit.run/0`, then halt).
#
# Runs as `elixir -pa <playwright ebin> test_runner_impl.exs <mode> <output dir> <browser> [<go file>]`:
#
#   * `artifacts` - one passing and one failing test, `trace: :retain_on_failure, screenshot:
#     :only_on_failure`. It prints "(ready=>true)" in the passing test and waits there until the
#     go file exists.
#   * `modules` - pooled browsers (a module's of ten tests, a test's of two options, a
#     failing module's, failed `setup_all`s', `parameterize:`) and a module with none; prints the
#     pool after the run:
#     `(report=>%{...})`.
#   * `max_failures` - `max_failures: 1`, a module holding a browser running when another
#     fails; prints the pool after the run.
#   * `pool_start` - `Playwright.Test.Pool.ensure_started/0` while the pool's name is
#     registered and its `init/1` still runs.
#   * `soft_errors` - tests whose matchers write missing snapshots (`snapshot_dir` next to the
#     output dir), one of them failing after that, one killed past its timeout.
#   * `steps` - a test failing in a boxed step, and one in an `assert`, with no browser.
#   * `assert_steps` - `config :playwright, :test, assert_steps: false`: a module with the
#     config's (ExUnit's `assert`) and one with `use Playwright.Test, assert_steps: true`, each a
#     test failing in an `assert`; prints each module's `assert` import.
#   * `soft` - soft matchers (`Expect.soft/1`): failing ones, then the rest of the body, then a
#     hard failure; and a passing one.
#   * `timeouts` - tests past their timeout: one in a Playwright call, one in `Process.sleep`, one
#     in a Playwright call after a slow `setup` before `use Playwright.Test`.
#   * `interrupt` - tests whose listener (`:dialog`, `:console`) or route handler fails before
#     they would hang.
#   * `setup_all_timeout` - modules with a `timeout` tag: a `setup_all` in `Process.sleep` (1 s),
#     one in a Playwright call after its context and page (6 s), and one that ends in time, whose
#     tests take longer together (5 s).
#   * `trace` - `trace: true` (`mix test --trace`): a test past its `timeout` tag passes, and a
#     `setup_all` past its module's.
#   * `rerun` - one failing and one passing test (writing a file of its own), `preserve_output:
#     :failures_only`; with a further `failed` argument, only the failing one, as `mix test
#     --failed` runs it (`only_test_ids`).
#   * `retry_modes` - a test per retry mode (trace and video), failing on the first run (`retry`
#     0) or always; with a further `failed` argument, only those, as `mix test --failed` runs them.
#   * `json` - `Playwright.Test.JSONFormatter` writing `report.json` next to the output dir, with
#     `capture_stdout: false`: a module with `trace: :on, screenshot: :on` (a passing test that
#     prints, attaches and steps, a failing
#     one in a describe, failing in a nested step), a plain ExUnit module (a passing and a
#     skipped test) and one whose `setup_all` fails.
#   * `late_reads` - a failing and a passing test, each with an `on_exit` callback registered
#     before `use Playwright.Test` (runs after the test's end) that prints what reads of its
#     closed page and context return, for the failing one once its reset worker's driver has
#     stopped: `(late=>name=>[...])`, a keyword list (its order fixed, unlike a map's).
#   * `on_exit` - the testing guide's page-error check in an `on_exit` callback (`Playwright.Test.on_exit/2`):
#     a test whose page error fails it there, and one whose check ignores it; each prints its
#     status from an `on_exit` callback that runs after the check: `(status=>name=>status)`. With
#     the JSON formatter, as `json`.
#   * `fail_table` - the truth table of `Playwright.Test.fail/2` and a plain test: a body that
#     passes, fails or soft-fails, with an `on_exit/1,2` callback that fails or not, and a test of
#     `fail/2` past its timeout in a Playwright call. Each test prints `info/1`'s
#     `(row=>name=>%{status: _, expected_status: _})` from an `on_exit` callback. And annotations
#     of a module, a describe and tests: a test failing as expected, one passing unexpectedly and
#     one whose condition is false, each printing `info/1`'s `(info=>name=>%{...})`. With the JSON
#     formatter, as `json`.
#   * `html` - `Playwright.Test.HTMLFormatter` writing `playwright-report/` next to the output dir
#     (`open: "never"`): the `json` mode's modules, and a test with an
#     annotation that prints and one of `Playwright.Test.fail/2`.
#   * `partition` - `Playwright.Test.PartitionFormatter` writing `partition-report/` next to the
#     output dir, the modules by `MIX_TEST_PARTITION`: in `1` a passing test that prints and attaches (a body, a 3 MB file), one of
#     `Playwright.Test.fail/2` and a failing one in a describe (its trace and screenshot kept), in
#     `2` a passing and a skipped test and a module whose `setup_all` fails.
#   * `stdout` - a traced test with `@tag capture_log: true` writing to stdout (itself, from a
#     `Task`, inside `capture_io`, `with_io` and `capture_log`, from a `start_supervised` process
#     and a `Task.Supervisor` task) and starting an `Agent` and a process printing `tick` every ms
#     that outlive it: an `on_exit` callback run after the test's end checks the agent is led by
#     the former group leader again and can write (`(agent=>true)`), and stops the ticker
#     (`(ticker=>normal)`). With the JSON formatter, as `json`.

# credo:disable-for-this-file Credo.Check.Warning.WrongTestFilename

Playwright.ClientProcess.halt_on_stdin_eof()
Logger.configure(level: :info)

[mode, output_dir, browser_name | _] = System.argv()

Application.put_env(:playwright, :test,
  browser_name: String.to_atom(browser_name),
  output_dir: output_dir,
  snapshot_dir: Path.join(Path.dirname(output_dir), "snapshots"),
  trace: :retain_on_failure,
  screenshot: :only_on_failure,
  preserve_output: if(mode == "rerun", do: :failures_only, else: :always),
  # `modules` holds ten workers at once, four of them failed scopes': under fewer workers a release
  # trims a warm worker when it comes before the failed ones'.
  workers: if(mode == "modules", do: 10, else: 8),
  assert_steps: mode != "assert_steps",
  # The off path: printed, not captured.
  capture_stdout: mode != "json",
  json_output_file:
    if(mode in ["json", "on_exit", "annotations", "fail_table", "stdout"],
      do: Path.join(Path.dirname(output_dir), "report.json")
    ),
  html_report: [output_folder: Path.join(Path.dirname(output_dir), "playwright-report"), open: "never"],
  partition_report_dir: Path.join(Path.dirname(output_dir), "partition-report")
)

# The test build's .app lists the test-only deps: start the library's own tree.
:ok = Application.load(:playwright)
{:ok, _} = Application.ensure_all_started(:crypto)
{:ok, _} = Playwright.Application.start(:normal, [])

max_failures = if mode == "max_failures", do: 1, else: :infinity
# `mix test --failed`'s filter.
only_test_ids =
  if Enum.at(System.argv(), 3) == "failed" do
    case mode do
      "rerun" ->
        MapSet.new([{RerunTest, :"test fails"}])

      "retry_modes" ->
        MapSet.new(
          ["first retry", "all retries", "first failure", "failure and retries"],
          &{RetryModesTest, :"test #{&1}"}
        )
    end
  end

ExUnit.start(
  autorun: false,
  max_cases: 8,
  max_failures: max_failures,
  trace: mode == "trace",
  only_test_ids: only_test_ids,
  formatters:
    [ExUnit.CLIFormatter] ++
      if(mode in ["json", "on_exit", "annotations", "fail_table", "stdout"],
        do: [Playwright.Test.JSONFormatter],
        else: []
      ) ++
      if(mode == "html", do: [Playwright.Test.HTMLFormatter], else: []) ++
      if(mode == "partition", do: [Playwright.Test.PartitionFormatter], else: [])
)

# What the modules saw: `{label, scope, playwright}` (the scope: the pid that holds the workers).
:ets.new(:report, [:named_table, :public, :bag])

defmodule Report do
  def put(label, scope, browser),
    do: :ets.insert(:report, {label, scope, Playwright.Test.BrowserPool.playwright(browser)})

  # Polls until `label` is in the report.
  def await(label, attempts \\ 100) do
    cond do
      :ets.member(:report, label) -> :ok
      attempts == 0 -> raise "#{inspect(label)} not reported"
      true -> Process.sleep(50) && await(label, attempts - 1)
    end
  end

  # Prints the pool after the run, before it stops the drivers: `after_suite` callbacks run
  # newest first, and the pool registers its own when it starts (on first use).
  def after_suite, do: ExUnit.after_suite(&print/1)

  # The labels of the idle workers' warm drivers, how many scopes hold workers, and per label how
  # many scopes and drivers its tests saw.
  def print(_stats) do
    state = :sys.get_state(Playwright.Test.Pool)
    reported = :ets.tab2list(:report)
    # A driver's connection names it (every driver's Playwright has the same guid).
    label_of = Map.new(reported, fn {label, _scope, playwright} -> {playwright.conn, label} end)

    free =
      for {pid, %{scope: nil, key: key}} <- state.workers,
          key != nil,
          do: label_of[:sys.get_state(pid).playwright.conn]

    count = fn by ->
      reported |> Enum.group_by(&elem(&1, 0), by) |> Map.new(fn {l, xs} -> {l, length(Enum.uniq(xs))} end)
    end

    report = %{
      free: Enum.sort(free),
      holds: map_size(state.scopes),
      scopes: count.(&elem(&1, 1)),
      drivers: count.(&elem(&1, 2).conn)
    }

    IO.puts("(report=>#{inspect(report)})")
  end
end

case mode do
  "artifacts" ->
    defmodule SampleTest do
      use Playwright.Case, async: true

      test "passes", %{page: page} do
        Page.set_content!(page, "<h1>Passes</h1>")
        IO.puts("(ready=>true)")
        [_, _, _, go] = System.argv()
        wait = fn wait -> if !File.exists?(go), do: Process.sleep(50) && wait.(wait) end
        wait.(wait)
      end

      test "fails", %{page: page} do
        Page.set_content!(page, "<h1>Fails</h1>")
        flunk("on purpose")
      end
    end

  "modules" ->
    # Driver options per label (`driver: [env: ...]`), so no scope reuses another's driver.
    defmodule Key do
      def opts(label), do: [driver: [env: [{"PW_MODULE", to_string(label)}]]]
    end

    alias Playwright.Test.BrowserPool

    defmodule TenTest do
      # The module's hold: two browser options, a worker each.
      use ExUnit.Case, async: true
      use Playwright.Test

      setup_all do
        browser = BrowserPool.browser(Key.opts(:ten))
        other = BrowserPool.browser(Key.opts(:ten) ++ [launch_options: [timeout: 30_001]])
        %{browser: browser, other: other, scope: self()}
      end

      for i <- 1..10 do
        test "#{i}", ctx do
          Report.put(:ten, ctx.scope, ctx.browser)
          if unquote(i) == 1, do: Report.put(:ten, ctx.scope, ctx.other)
        end
      end
    end

    defmodule TwoDriversTest do
      # A test's hold: two options, two drivers.
      use ExUnit.Case, async: true
      use Playwright.Test

      test "two options" do
        Report.put(:two_a, self(), BrowserPool.browser(Key.opts(:two_a)))
        Report.put(:two_b, self(), BrowserPool.browser(Key.opts(:two_b)))
      end
    end

    defmodule FailsTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      setup_all do
        browser = BrowserPool.browser(Key.opts(:fails))
        Report.after_suite()
        %{browser: browser, scope: self()}
      end

      test "fails", ctx do
        Report.put(:fails, ctx.scope, ctx.browser)
        flunk("on purpose")
      end
    end

    # A failed `setup_all` (raised, past its timeout, taken down by a linked process) stops its
    # module's drivers at the module's end (its `on_exit` release).
    defmodule SetupAllRaisesTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      setup_all do
        Report.put(:setup_all_raised, self(), BrowserPool.browser(Key.opts(:setup_all_raised)))
        raise "on purpose"
      end

      test "never runs", do: :ok
    end

    defmodule SetupAllTimesOutTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      @moduletag timeout: 1000

      setup_all do
        Report.put(:setup_all_timed_out, self(), BrowserPool.browser(Key.opts(:setup_all_timed_out)))
        Process.sleep(:infinity)
      end

      test "never runs", do: :ok
    end

    defmodule SetupAllLinkedCrashTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      setup_all do
        Report.put(:setup_all_crashed, self(), BrowserPool.browser(Key.opts(:setup_all_crashed)))
        spawn_link(fn -> exit(:boom) end)
        Process.sleep(:infinity)
      end

      test "never runs", do: :ok
    end

    defmodule ParamTest do
      # Both parameter sets hold their drivers at once.
      use ExUnit.Case, async: true, parameterize: [%{n: 1}, %{n: 2}]
      use Playwright.Test

      setup_all do: %{browser: BrowserPool.browser(Key.opts(:param)), scope: self()}

      test "holds", %{n: n} = ctx do
        Report.put(:"param_#{n}", ctx.scope, ctx.browser)
        Report.await(:"param_#{3 - n}")
      end
    end

    defmodule NoBrowserTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      test "asks for none" do
        refute Enum.any?(Map.values(:sys.get_state(Playwright.Test.Pool).workers), &(&1.scope == self()))
      end
    end

  "max_failures" ->
    defmodule HeldTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      setup_all do
        browser = Playwright.Test.BrowserPool.browser()
        Report.put(:held, self(), browser)
        Report.after_suite()
        %{browser: browser}
      end

      for i <- 1..3, do: test("#{i}", do: Process.sleep(500))
    end

    defmodule FailsTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      test "fails once the other module runs" do
        Report.await(:held)
        flunk("on purpose")
      end
    end

  "soft_errors" ->
    defmodule SoftErrorsTest do
      use Playwright.Case, async: true

      # A missing aria snapshot is written past the matcher's timeout: a short one.
      test "writes a snapshot", %{page: page} do
        Page.set_content!(page, "<h1>One</h1>")
        Expect.to_match_aria_snapshot!(page, timeout: 500)
      end

      test "writes two", %{page: page} do
        Page.set_content!(page, "<h1>Two</h1>")
        Expect.to_match_aria_snapshot!(page, name: "two.aria.yml", timeout: 500)
        Task.await(Task.async(fn -> Expect.to_have_screenshot!(page, name: "two.png") end))
      end

      test "fails after writing one", %{page: page} do
        Page.set_content!(page, "<h1>Three</h1>")
        Expect.to_match_aria_snapshot!(page, timeout: 500)
        flunk("on purpose")
      end

      @tag timeout: 4_000
      test "is killed after writing one", %{page: page} do
        Page.set_content!(page, "<h1>Four</h1>")
        # A missing aria snapshot is written past the matcher's timeout.
        Expect.to_match_aria_snapshot!(page, timeout: 500)
        Process.sleep(:infinity)
      end
    end

  "soft" ->
    defmodule SoftTest do
      use Playwright.Case, async: true

      test "continues after a soft failure", %{page: page} do
        Page.set_content!(page, "<h1>One</h1>")
        heading = Page.locator(page, "h1")
        assert :ok = heading |> Expect.soft() |> Expect.to_have_text!("Uno", timeout: 100)
        IO.puts("(continued=>true)")
      end

      test "soft failures, then a hard one", %{page: page} do
        Page.set_content!(page, "<h1>Two</h1>")
        heading = Page.locator(page, "h1")
        assert :ok = heading |> Expect.soft() |> Expect.to_have_text("Dos", timeout: 100)
        assert :ok = heading |> Expect.not_() |> Expect.soft() |> Expect.to_have_text!("Two", timeout: 100)
        Expect.to_have_text!(heading, "Deux", timeout: 100)
      end

      test "passes", %{page: page} do
        Page.set_content!(page, "<h1>Three</h1>")
        page |> Page.locator("h1") |> Expect.soft() |> Expect.to_have_text!("Three")
      end
    end

  "steps" ->
    defmodule StepsTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      alias Playwright.Test

      test "fails in a boxed step" do
        Test.step "outer" do
          # (the boxed call)
          log_in()
          :unreachable
        end
      end

      defp log_in do
        Test.step "log in", box: true do
          # (inside the boxed step)
          raise "cannot log in"
        end
      end

      test "fails in an assert" do
        assert {:ok, value} = {:ok, 1}
        # (the failing assert)
        assert value + 1 == 3
      end

      test "fails in a nested step" do
        Test.step "outer" do
          Test.step "inner" do
            # (the nested assert)
            assert 1 + 1 == 3
          end
        end
      end

      test "fails raised again from a rescue" do
        Test.step "outer" do
          try do
            Test.step("inner", fn -> assert 1 == 2 end)
          rescue
            error ->
              Test.step("while raised on", fn -> :screenshot end)
              # credo:disable-for-lines:2 Credo.Check.Warning.RaiseInsideRescue
              # (raised again)
              raise error
          end
        end
      end

      test "fails reraised from a rescue" do
        Test.step "outer" do
          try do
            # (the reraised assert)
            Test.step("inner", fn -> assert 1 == 2 end)
          rescue
            error ->
              try do
                assert 3 == 4
              rescue
                _rescued -> :ok
              end

              reraise error, __STACKTRACE__
          end
        end
      end

      test "fails with a message" do
        Test.step "outer" do
          # (the message assert)
          assert 1 == 2, "never"
        end
      end
    end

  # Each fails at once, as the callback's error stops it; it would hang past its timeout.
  "interrupt" ->
    # Prints how long each test ran, without its teardown: `(duration=><ms>)`.
    defmodule InterruptDuration do
      def print(%{test_pid: test_pid}) do
        ExUnit.Callbacks.on_exit(fn -> IO.puts("(duration=>#{Playwright.Test.info(test_pid).duration})") end)
      end
    end

    # The dialog it doesn't accept would hang the call. The open dialog then blocks the
    # teardown's screenshot and snapshot for their 5 s each.
    defmodule InterruptDialogTest do
      use Playwright.Case, async: true

      setup {InterruptDuration, :print}

      @tag timeout: 45_000
      test "fails in a dialog listener", %{page: page} do
        Page.on(page, :dialog, fn dialog ->
          assert Playwright.Dialog.message(dialog) == "expected"
          Playwright.Dialog.accept!(dialog)
        end)

        Page.evaluate!(page, "() => alert('actual')")
      end
    end

    defmodule InterruptTest do
      use Playwright.Case, async: true

      @moduletag timeout: 45_000
      setup {InterruptDuration, :print}

      # The soft error recorded before it is reported with it.
      test "fails softly, then in a console listener", %{page: page} do
        Page.set_content!(page, "<h1>One</h1>")
        page |> Page.locator("h1") |> Expect.soft() |> Expect.to_have_text!("Uno", timeout: 100)
        Page.on(page, :console, fn _message -> raise "after soft boom" end)
        Page.evaluate!(page, "() => console.log('actual')")
        Process.sleep(:infinity)
      end

      test "fails in a console listener", %{page: page} do
        Page.on(page, :console, fn message -> assert Playwright.ConsoleMessage.text(message) == "expected" end)
        Page.set_content!(page, "<h1>Logs</h1>")
        Page.evaluate!(page, "() => console.log('actual')")
        Process.sleep(:infinity)
      end

      test "fails in a route handler", %{page: page} do
        Page.route!(page, "**/*", fn route ->
          Playwright.Route.fulfill!(route, body: "ok")
          raise "route boom"
        end)

        Page.goto!(page, "http://interrupt.test/")
        Process.sleep(:infinity)
      end
    end

  "timeouts" ->
    defmodule TimeoutsTest do
      use Playwright.Case, async: true

      @tag timeout: 3000
      test "hangs in a Playwright call", %{page: page} do
        Page.set_content!(page, "<h1>Hangs</h1>")
        Page.wait_for_selector!(page, "#never")
      end

      @tag timeout: 3000
      test "hangs elsewhere", %{page: page} do
        Page.set_content!(page, "<h1>Sleeps</h1>")
        Process.sleep(:infinity)
      end
    end

    # ExUnit's timeout counts the setup callbacks before the registration's too.
    defmodule SlowSetupTest do
      use ExUnit.Case, async: true

      alias Playwright.{Browser, BrowserContext, Page}

      setup do
        Process.sleep(1500)
      end

      use Playwright.Test

      setup_all do
        %{browser: Playwright.Test.BrowserPool.browser()}
      end

      @tag timeout: 3000
      test "hangs in a Playwright call after a slow setup", %{browser: browser} do
        page = browser |> Browser.new_context!() |> BrowserContext.new_page!()
        Page.wait_for_selector!(page, "#never")
      end
    end

  "setup_all_timeout" ->
    defmodule SetupAllSleepsTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      @moduletag timeout: 1000

      setup_all do
        Process.sleep(:infinity)
      end

      test "never runs", do: :ok
    end

    defmodule SetupAllHangsTest do
      use Playwright.Case, async: true

      alias Playwright.{Browser, BrowserContext, Page}

      # Time for the context and page on a slow browser (the launch is not counted): the deadline
      # lands in the wait, unless they take that long.
      @moduletag timeout: 6000

      setup_all %{browser: browser} do
        page = browser |> Browser.new_context!() |> BrowserContext.new_page!()
        Page.wait_for_selector!(page, "#never")
      end

      test "never runs", do: :ok
    end

    # The callbacks end in time: the module's tests outlast its timeout together.
    defmodule SetupAllInTimeTest do
      use Playwright.Case, async: true

      @moduletag timeout: 5000

      for i <- 1..3 do
        test "takes 2 s #{i}", %{page: page} do
          Process.sleep(2000)
          Page.set_content!(page, "<h1>In time</h1>")
        end
      end
    end

  "rerun" ->
    defmodule RerunTest do
      use Playwright.Case, async: true

      test "passes", %{page: page} do
        Page.set_content!(page, "<h1>Passes</h1>")
        File.write!(Playwright.Test.output_path("note.txt"), "")
      end

      test "fails", %{page: page} do
        Page.set_content!(page, "<h1>Fails</h1>")
        flunk("on purpose")
      end
    end

  "retry_modes" ->
    defmodule RetryModesTest do
      use Playwright.Case, async: true

      @moduletag Playwright.Test.use(screenshot: :off)

      # Fails on the first run only, passes under `--failed`.
      defp flaky(page) do
        Page.set_content!(page, "<h1>Retry #{Playwright.Test.info().retry}</h1>")
        if Playwright.Test.info().retry == 0, do: flunk("first run")
      end

      @tag Playwright.Test.use(trace: :on_first_retry, video: :on_first_retry)
      test("first retry", %{page: page}, do: flaky(page))

      @tag Playwright.Test.use(trace: :on_all_retries, video: :on_all_retries)
      test("all retries", %{page: page}, do: flaky(page))

      @tag Playwright.Test.use(
             trace: :retain_on_first_failure,
             video: :retain_on_first_failure,
             screenshot: :on_first_failure
           )
      test "first failure", %{page: page} do
        Page.set_content!(page, "<h1>Fails</h1>")
        flunk("always")
      end

      @tag Playwright.Test.use(trace: :retain_on_failure_and_retries, video: :retain_on_failure_and_retries)
      test("failure and retries", %{page: page}, do: flaky(page))

      @tag Playwright.Test.use(trace: :retain_on_failure_and_retries, video: :retain_on_failure_and_retries)
      test("failure and retries passing", %{page: page}, do: Page.set_content!(page, "<h1>Passes</h1>"))
    end

  mode when mode in ["json", "html"] ->
    if mode == "html" do
      defmodule HtmlExtrasTest do
        use Playwright.Case, async: true

        @tag Test.annotate(type: "issue", description: "https://example.com/1")
        test "annotated and prints", %{page: page} do
          IO.puts("hello from stdout")
          Page.set_content!(page, "<h1>Annotated</h1>")
        end

        @tag Test.fail()
        test "fails as expected", do: flunk("expected")

        # Without a trace: its call's `pw:api` step is in the report all the same.
        @tag Test.use(trace: :off)
        test("untraced", %{page: page}, do: Page.set_content!(page, "<h1>Untraced</h1>"))
      end
    end

    defmodule JsonTest do
      use Playwright.Case, async: true, trace: :on, screenshot: :on

      test "passes", %{page: page} do
        IO.puts("(printed=>uncaptured)")
        Page.set_content!(page, "<h1>Passes</h1>")
        Test.attach("note", body: "hello")

        Test.step "outer" do
          Test.step("inner", fn -> :ok end)
          Expect.to_be_visible!(Page.get_by_role(page, :heading))
        end
      end

      describe "checkout" do
        test "fails", %{page: page} do
          Page.set_content!(page, "<h1>Fails</h1>")
          Test.step("pay", do: Test.step("charge", fn -> flunk("on purpose") end))
        end
      end
    end

    defmodule JsonPlainTest do
      use ExUnit.Case, async: true

      test "passes", do: :ok

      @tag :skip
      test "skips", do: :ok
    end

    defmodule JsonSetupAllTest do
      use ExUnit.Case, async: true

      setup_all do
        raise "setup_all on purpose"
      end

      test "does not run", do: :ok
    end

  "partition" ->
    case System.fetch_env!("MIX_TEST_PARTITION") do
      "1" ->
        defmodule PartitionOneTest do
          use Playwright.Case, async: true

          test "passes in one", %{page: page} do
            IO.puts("from partition one")
            Page.set_content!(page, "<h1>One</h1>")
            Test.attach("note", body: "hello")
            big = Playwright.Test.output_path("big.bin")
            File.write!(big, :crypto.strong_rand_bytes(3_000_000))
            Test.attach("big", path: big)
          end

          @tag Test.fail()
          test "fails as expected in one", do: flunk("expected")

          describe "checkout" do
            test "fails in one", %{page: page} do
              Page.set_content!(page, "<h1>Fails</h1>")
              Test.step("pay", fn -> flunk("on purpose") end)
            end
          end
        end

      "2" ->
        defmodule PartitionTwoTest do
          use ExUnit.Case, async: true

          test "passes in two", do: :ok

          @tag :skip
          test "skips in two", do: :ok
        end

        defmodule PartitionSetupAllTest do
          use ExUnit.Case, async: true

          setup_all do
            raise "setup_all on purpose"
          end

          test "does not run in two", do: :ok
        end
    end

  "on_exit" ->
    defmodule OnExitTest do
      use Playwright.Case, async: true

      # Runs after the check, which comes later.
      setup %{test: name, test_pid: test_pid} do
        on_exit(fn -> IO.puts("(status=>#{name}=>#{inspect(Playwright.Test.info(test_pid).status)})") end)
      end

      # The testing guide's "A check after the test".
      setup %{page: page} = ctx do
        {:ok, errors} = Agent.start(fn -> [] end)
        Page.on(page, :page_error, fn error -> Agent.update(errors, &(&1 ++ [error])) end)

        on_exit(fn ->
          page_errors = Agent.get(errors, & &1)
          Agent.stop(errors)
          if !ctx[:ignore_js_errors], do: assert(page_errors == [], "unhandled page errors")
        end)

        %{errors: errors}
      end

      defp page_error(page, errors) do
        Page.set_content!(
          page,
          "<h1>Page error</h1><script>setTimeout(() => { throw new Error('page boom') })</script>"
        )

        Expect.poll!(fn -> length(Agent.get(errors, & &1)) end, &assert(&1 == 1))
      end

      test("fails in on_exit", %{page: page, errors: errors}, do: page_error(page, errors))

      @tag :ignore_js_errors
      test("passes in on_exit", %{page: page, errors: errors}, do: page_error(page, errors))
    end

  "fail_table" ->
    defmodule FailTableTest do
      use Playwright.Case, async: true

      setup %{test: name, test_pid: test_pid} do
        on_exit(fn ->
          info = Map.take(Playwright.Test.info(test_pid), [:status, :expected_status])
          IO.puts("(row=>#{name}=>#{inspect(info)})")
        end)
      end

      defp body(page, :passes), do: Page.set_content!(page, "<h1>One</h1>")

      defp body(page, :fails) do
        body(page, :passes)
        flunk("on purpose")
      end

      defp body(page, :soft_fails) do
        body(page, :passes)
        page |> Page.locator("h1") |> Expect.soft() |> Expect.to_have_text!("Uno", timeout: 100)
      end

      for marked <- [true, false], body <- [:passes, :fails, :soft_fails], on_exit <- [false, true] do
        @tag Test.fail(marked)
        @tag body: body, on_exit: on_exit
        test "#{if marked, do: "fail", else: "plain"}: body #{body}#{if on_exit, do: ", on_exit fails"}", ctx do
          if ctx.on_exit, do: on_exit(fn -> raise "teardown" end)
          body(ctx.page, ctx.body)
        end
      end

      # The recorder's timeout closes the contexts and fails the hung call, or ExUnit's kill wins.
      @tag Test.fail()
      @tag timeout: 3_000
      test "fail: times out in the body", %{page: page} do
        Page.set_content!(page, "<h1>Hangs</h1>")
        Locator.wait_for!(Page.locator(page, "#never"))
      end
    end

    defmodule AnnotationsTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      alias Playwright.Test

      @moduletag Test.annotate(type: "feature", description: "checkout")

      setup %{test: name, test_pid: test_pid} do
        on_exit(fn ->
          info = Map.take(Test.info(test_pid), [:status, :expected_status, :annotations, :attachments])
          IO.puts("(info=>#{name}=>#{inspect(info)})")
        end)
      end

      describe "known bugs" do
        @describetag Test.annotate(%{type: "suite"})

        @tag Test.fail()
        @tag Test.annotate([[type: "issue", description: "https://example.com/1"]])
        test "fails as expected" do
          Test.step("pay", fn -> :ok end)
          flunk("on purpose")
        end

        @tag Test.fail("fixed meanwhile")
        test "passes unexpectedly" do
          Test.step("pay", fn -> :ok end)
        end
      end

      @tag Test.fail(false, "not on this browser")
      test "passes with a false condition", do: :ok
    end

  "stdout" ->
    defmodule Printer do
      use GenServer

      def start_link(_arg), do: GenServer.start_link(__MODULE__, nil)

      def init(nil) do
        IO.puts("init")
        Process.flag(:trap_exit, true)
        {:ok, nil}
      end

      def terminate(_reason, nil), do: IO.puts("(terminate=>printed)")
    end

    defmodule StdoutTest do
      use ExUnit.Case, async: true

      import ExUnit.CaptureIO
      import ExUnit.CaptureLog
      require Logger

      # Before `use Playwright.Test`: its `on_exit` callback runs after the test's end.
      setup %{test: name} do
        former = Process.group_leader()

        on_exit(fn ->
          agent = :persistent_term.get({__MODULE__, name})
          # Given back after the test's end: its group leader exits once none is left.
          {:group_leader, leader} = Process.info(agent, :group_leader)

          if leader != former do
            ref = Process.monitor(leader)
            receive(do: ({:DOWN, ^ref, :process, _, _} -> :ok))
          end

          led? = Agent.get(agent, fn _ -> Process.group_leader() end) == former
          Agent.get(agent, fn _ -> IO.puts("(late=>written)") end)
          IO.puts("(agent=>#{led?})")

          # Printed through the test's end and the hand-back, it stops normally.
          ticker = :persistent_term.get({__MODULE__, :ticker})
          ref = Process.monitor(ticker)
          send(ticker, :stop)
          receive(do: ({:DOWN, ^ref, :process, _, reason} -> IO.puts("(ticker=>#{reason})")))
        end)
      end

      defp tick do
        receive do
          :stop -> :ok
        after
          1 ->
            IO.puts("tick")
            tick()
        end
      end

      defp capture, do: :ets.lookup_element(Playwright.Test.Results.table(), {:stdio, self()}, 2)

      use Playwright.Test, trace: :on

      @tag capture_log: true
      test "writes" do
        IO.puts("hello")
        IO.write(:stdio, "no newline")
        Task.await(Task.async(fn -> IO.puts("from a task") end))
        # Each swaps the group leader for its function, then puts the capture back.
        assert capture_io(fn -> IO.puts("captured") end) == "captured\n"
        assert Process.group_leader() == capture()
        assert with_io(fn -> IO.puts("with_io") end) == {:ok, "with_io\n"}
        assert Process.group_leader() == capture()
        # Logger's output isn't the group leader's: `capture_log` and the tag work as without it.
        assert capture_log(fn -> Logger.warning("logged") && IO.puts("in capture_log") end) =~ "logged"
        Logger.warning("(tagged=>log)")
        start_supervised!(Printer)
        {:ok, tasks} = Task.Supervisor.start_link()
        Task.await(Task.Supervisor.async_nolink(tasks, fn -> IO.puts("from a supervised task") end))
        {:ok, agent} = Agent.start(fn -> nil end)
        :persistent_term.put({__MODULE__, :"test writes"}, agent)
        :persistent_term.put({__MODULE__, :ticker}, spawn(&tick/0))
        IO.puts("ünïcode")
      end
    end

  "late_reads" ->
    defmodule LateReadsTest do
      use ExUnit.Case, async: true

      alias Playwright.BrowserContext
      alias Playwright.Page

      setup_all do
        :ets.new(__MODULE__, [:public, :named_table])
        :ok
      end

      # Before the registration: runs after the test's end, its contexts closed, a failed
      # test's worker reset.
      setup %{test: name} do
        test_pid = self()

        on_exit(fn ->
          [{_, %{context: context, page: page}}] = :ets.take(__MODULE__, test_pid)

          # A failed test's worker resets (`Playwright.Test.Pool`): its driver stops around now
          # (a cast), its connection's table with it. Once it has, as reads race it before.
          if Playwright.Test.info(test_pid).status == :failed do
            ref = Process.monitor(page.conn)

            receive do
              {:DOWN, ^ref, :process, _, _} -> :ok
            after
              10_000 -> raise "the failed test's driver was not stopped"
            end
          end

          read = fn fun ->
            try do
              fun.()
            rescue
              Playwright.TargetClosedError -> :raised
            end
          end

          reads = [
            page_closed: Page.is_closed(page),
            context_closed: BrowserContext.is_closed(context),
            url: read.(fn -> Page.url(page) end),
            pages: read.(fn -> BrowserContext.pages(context) end)
          ]

          IO.puts("(late=>#{name}=>#{inspect(reads)})")
        end)
      end

      use Playwright.Test

      setup do
        context = Playwright.Browser.new_context!(Playwright.Test.BrowserPool.browser())
        page = BrowserContext.new_page!(context)
        :ets.insert(__MODULE__, {self(), %{context: context, page: page}})
        :ok
      end

      test("fails", do: flunk("on purpose"))
      test("passes", do: :ok)
    end

  "pool_start" ->
    # Stands in for the pool, whose name is registered before its `init/1` runs: this one's
    # creates the table after a while.
    defmodule SlowInit do
      use GenServer

      def init(nil) do
        Process.sleep(200)
        :ets.new(Playwright.Test.Results.table(), [:named_table, :public, :set])
        {:ok, nil}
      end

      def handle_call(_request, _from, state), do: {:reply, :ok, state}
    end

    defmodule PoolStartTest do
      use ExUnit.Case, async: true

      test "a caller racing the pool's start gets it once its table exists" do
        spawn(fn -> GenServer.start(SlowInit, nil, name: Playwright.Test.Pool) end)
        wait = fn wait -> if !Process.whereis(Playwright.Test.Pool), do: Process.sleep(1) && wait.(wait) end
        wait.(wait)
        Playwright.Test.Pool.ensure_started()
        assert Playwright.Test.Results.started?()
      end
    end

  "assert_steps" ->
    defmodule ConfigOffTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      IO.puts("(config_off=>#{inspect(Macro.Env.lookup_import(__ENV__, {:assert, 1}))})")

      test "fails with config off" do
        assert 1 + 1 == 2
        assert Process.get(:not_set, 1) == 2
      end
    end

    defmodule UseOnTest do
      use ExUnit.Case, async: true
      use Playwright.Test, assert_steps: true

      IO.puts("(use_on=>#{inspect(Macro.Env.lookup_import(__ENV__, {:assert, 1}))})")

      test "fails with use on" do
        assert 1 + 1 == 2
        assert Process.get(:not_set, 1) == 2
      end
    end

  "trace" ->
    defmodule TraceTest do
      use Playwright.Case, async: true

      @tag timeout: 500
      test "runs past its timeout", %{page: page} do
        assert :sys.get_state(Playwright.Test.Recorder.lookup(self())).timer == nil
        Process.sleep(1000)
        Page.set_content!(page, "<h1>Open</h1>")
      end
    end

    defmodule TraceSetupAllTest do
      use ExUnit.Case, async: true
      use Playwright.Test

      @moduletag timeout: 500

      setup_all do
        Process.sleep(1000)
      end

      test "runs after a setup_all past its timeout", do: :ok
    end
end

ExUnit.run()
System.halt(0)
