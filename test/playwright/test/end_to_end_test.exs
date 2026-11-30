defmodule Playwright.Test.EndToEndTest do
  # Suites on `Playwright.Test` in a child BEAM (`test/support/test_runner_impl.exs`): only the
  # failing test keeps its artifacts and gets `error-context.md`, no driver outlives the halted
  # VM (`after_suite`), each scope's workers go back idle at its end (their drivers stopped
  # after a failure), also when `max_failures` stops the run, a test fails with the
  # snapshots its matchers wrote and with its soft matchers' failures, and a failing step's error
  # as ExUnit reports it and in the trace, and a rerun under `--failed` writes a `-retry1` dir.
  use ExUnit.Case, async: true

  alias Playwright.RemoteServer.ChildProcess

  @moduletag :tmp_dir
  @moduletag timeout: 60_000

  defp start(mode, tmp_dir, args \\ []) do
    ebin = Path.dirname(:code.which(Playwright))
    script = Path.join([__DIR__, "..", "..", "support", "test_runner_impl.exs"])
    browser = System.get_env("BROWSER", "chromium")
    args = ["-pa", ebin, script, mode, Path.join(tmp_dir, "test-results"), browser | args]
    child = ChildProcess.start(System.find_executable("elixir"), args, %{"PWTEST_UNDER_TEST" => nil})
    on_exit(fn -> ChildProcess.stop(child) end)
    child
  end

  defp report(child) do
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    [_, report] = Regex.run(~r/\(report=>(%\{.*\})\)/, output)
    {report, []} = Code.eval_string(report)
    {output, report}
  end

  test "only the failure keeps artifacts, and no driver survives the VM", %{tmp_dir: tmp_dir} do
    go = Path.join(tmp_dir, "go")
    child = start("artifacts", tmp_dir, [go])

    ChildProcess.await(child, &if(&1 =~ "(ready=>true)", do: {:ok, true}))
    drivers = child |> ChildProcess.pid() |> descendants() |> Enum.filter(&(elem(&1, 1) =~ "run-driver"))
    assert [_] = drivers
    File.write!(go, "")

    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"2 tests, 1 failure|Result: 1/2 passed"
    # The trace hint follows ExUnit's failures and summary, not the failure before its own.
    [_, after_failure] = String.split(output, "test fails (SampleTest)")
    [_, after_summary] = String.split(after_failure, ~r"2 tests, 1 failure|Result: 1/2 passed")
    assert after_summary =~ ~r/\nTrace of ".*fails": mix playwright.cli show-trace .*fails-[0-9a-f]{5}\/trace.zip\n/
    # The halt came after the drivers had exited.
    assert alive(drivers) == []

    output_dir = Path.join(tmp_dir, "test-results")
    assert [dir] = File.ls!(output_dir)
    assert dir =~ ~r/fails-[0-9a-f]{5}$/
    assert Enum.sort(File.ls!(Path.join(output_dir, dir))) == ["error-context.md", "test-failed-1.png", "trace.zip"]
    error_context = File.read!(Path.join([output_dir, dir, "error-context.md"]))
    assert error_context =~ "- Name: test/support/test_runner_impl.exs >> fails"
    assert error_context =~ "ExUnit.AssertionError: on purpose"
    assert error_context =~ ~s(heading "Fails")
    assert error_context =~ ~r/^> \d+ +\| +flunk\("on purpose"\)$/m
  end

  test "a rerun under --failed writes -retry1 next to the first run's dir, a run without it removes both",
       %{tmp_dir: tmp_dir} do
    output_dir = Path.join(tmp_dir, "test-results")
    files = ["error-context.md", "test-failed-1.png", "trace.zip"]

    run = fn args ->
      child = start("rerun", tmp_dir, args)
      assert ChildProcess.exit_code(child, 60_000) == 0
      output_dir |> File.ls!() |> Enum.sort()
    end

    # `preserve_output: :failures_only`: the passing test's file is gone with its dir.
    assert [dir] = run.([])
    assert dir =~ ~r/^support-test_runner_impl-fails-[0-9a-f]{5}$/
    assert Enum.sort(File.ls!(Path.join(output_dir, dir))) == files
    first = File.read!(Path.join([output_dir, dir, "trace.zip"]))

    assert run.(["failed"]) == [dir, dir <> "-retry1"]
    assert File.read!(Path.join([output_dir, dir, "trace.zip"])) == first
    assert Enum.sort(File.ls!(Path.join(output_dir, dir <> "-retry1"))) == files
    assert File.read!(Path.join([output_dir, dir <> "-retry1", "error-context.md"])) =~ "on purpose"

    assert run.([]) == [dir]
    refute File.read!(Path.join([output_dir, dir, "trace.zip"])) == first
  end

  # An `on_exit` callback that runs after the test's end (a case template's): a passing test's
  # closed page and context still read, as the connection retains them; once a failed test's
  # worker has reset (its driver stopped), only the closed-state getters answer.
  test "late on_exit reads: all after a pass, the closed-state getters after a failure", %{tmp_dir: tmp_dir} do
    child = start("late_reads", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"2 tests, 1 failure|Result: 1/2 passed"

    assert output =~
             ~s|(late=>test passes=>[page_closed: true, context_closed: true, url: "about:blank", pages: []])|

    assert output =~ "(late=>test fails=>[page_closed: true, context_closed: true, url: :raised, pages: :raised])"
  end

  # Upstream's `_failWithError` of a fixture teardown's error: the test failed, for its artifacts.
  test "an on_exit callback's failure fails the test and keeps its artifacts; a passing one's are dropped",
       %{tmp_dir: tmp_dir} do
    child = start("on_exit", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)

    # ExUnit reports it as without `Playwright.Test.on_exit/2`.
    assert output =~ ~r"2 tests, 1 failure|Result: 1/2 passed"
    assert failure(output, "test fails in on_exit (OnExitTest)") =~ "unhandled page errors"
    assert output =~ "(status=>test fails in on_exit=>:failed)"
    assert output =~ "(status=>test passes in on_exit=>:passed)"

    output_dir = Path.join(tmp_dir, "test-results")
    assert [dir] = File.ls!(output_dir)
    assert dir =~ ~r/fails-in-on-exit-[0-9a-f]{5}$/
    assert Enum.sort(File.ls!(Path.join(output_dir, dir))) == ["error-context.md", "test-failed-1.png", "trace.zip"]

    assert File.read!(Path.join([output_dir, dir, "error-context.md"])) =~
             "ExUnit.AssertionError: unhandled page errors"

    {:ok, files} = :zip.unzip(String.to_charlist(Path.join([output_dir, dir, "trace.zip"])), [:memory])
    {_, trace} = List.keyfind(files, ~c"test.trace", 0)
    events = for event <- String.split(trace, "\n", trim: true), do: JSON.decode!(event)

    assert Enum.any?(
             events,
             &match?(%{"type" => "error", "message" => "ExUnit.AssertionError: unhandled page errors" <> _}, &1)
           )

    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))
    assert %{"expected" => 1, "unexpected" => 1} = report["stats"]
    [%{"specs" => specs}] = report["suites"]

    statuses =
      Map.new(specs, fn %{"title" => title, "tests" => [%{"results" => [result]}]} -> {title, result["status"]} end)

    assert statuses == %{"fails in on_exit" => "failed", "passes in on_exit" => "passed"}
  end

  test "the JSON formatter writes upstream's report, with each test's steps and artifacts' paths",
       %{tmp_dir: tmp_dir} do
    child = start("json", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))

    assert %{"rootDir" => root_dir, "projects" => [%{"name" => "", "id" => "", "retries" => 0}]} = report["config"]
    assert root_dir == Path.join(File.cwd!(), "test")
    assert %{"expected" => 2, "unexpected" => 1, "skipped" => 2, "flaky" => 0} = report["stats"]
    assert [%{"message" => setup_all_error}] = report["errors"]
    assert setup_all_error =~ "setup_all on purpose"

    file = "support/test_runner_impl.exs"

    assert [%{"title" => ^file, "file" => ^file, "line" => 0, "specs" => specs, "suites" => [describe]}] =
             report["suites"]

    assert Enum.map(specs, & &1["title"]) == ["passes", "passes", "skips", "does not run"]
    assert %{"title" => "checkout", "file" => ^file, "specs" => [failing]} = describe

    [passing, plain, skipped, not_run] = specs
    assert %{"ok" => true, "file" => ^file, "id" => id, "tests" => [test]} = passing
    assert id =~ ~r/^[0-9a-f]{20}-[0-9a-f]{20}$/
    assert %{"status" => "expected", "expectedStatus" => "passed", "projectName" => "", "results" => [result]} = test
    assert %{"status" => "passed", "retry" => 0, "errors" => [], "stdout" => [], "attachments" => attachments} = result
    refute Map.has_key?(result, "error")
    assert {:ok, _, _} = DateTime.from_iso8601(result["startTime"])

    assert [%{"title" => "outer", "duration" => duration, "steps" => [%{"title" => "inner"}]}] = result["steps"]
    assert is_integer(duration) and duration >= 0

    assert [
             %{"name" => "note", "contentType" => "text/plain", "body" => body},
             %{"name" => "screenshot", "contentType" => "image/png", "path" => screenshot},
             %{"name" => "trace", "contentType" => "application/zip", "path" => trace}
           ] = attachments

    assert Base.decode64!(body) == "hello"
    assert Path.basename(screenshot) == "test-finished-1.png" and File.exists?(screenshot)
    assert Path.basename(trace) == "trace.zip" and File.exists?(trace)
    assert Path.dirname(trace) =~ ~r/support-test_runner_impl-passes-[0-9a-f]{5}$/
    # The screenshot's attachment, a step of its own, is in the trace.
    assert trace_text(trace) =~ ~s("title":"Attach \\"screenshot\\"")

    assert %{"ok" => false, "tests" => [%{"status" => "unexpected", "results" => [result]}]} = failing

    assert %{"status" => "failed", "error" => error, "errors" => [%{"message" => message, "location" => location}]} =
             result

    assert error["message"] =~ "ExUnit.AssertionError: on purpose"
    assert message =~ "on purpose"
    assert %{"file" => location_file, "line" => _, "column" => 0} = location
    assert location_file == Path.join(File.cwd!(), "test/support/test_runner_impl.exs")
    assert result["errorLocation"] == location

    assert [%{"title" => "pay", "error" => %{"message" => _}, "steps" => [%{"title" => "charge", "error" => _}]}] =
             result["steps"]

    assert ["screenshot", "error-context", "trace"] = Enum.map(result["attachments"], & &1["name"])
    assert Enum.all?(result["attachments"], &File.exists?(&1["path"]))

    # A test without `Playwright.Test`: ExUnit's fields only.
    assert %{"tests" => [%{"status" => "expected", "results" => [%{"status" => "passed", "attachments" => []}]}]} =
             plain

    refute Map.has_key?(hd(hd(plain["tests"])["results"]), "steps")

    assert %{
             "tests" => [
               %{"status" => "skipped", "expectedStatus" => "skipped", "results" => [%{"status" => "skipped"}]}
             ]
           } =
             skipped

    assert %{"ok" => true, "tests" => [%{"status" => "skipped", "results" => []}]} = not_run
  end

  test "annotations and Test.fail: an expected failure passes, an unexpected pass fails, artifacts by both",
       %{tmp_dir: tmp_dir} do
    child = start("annotations", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"3 tests, 1 failure|Result: 2/3 passed"
    assert failure(output, "test known bugs passes unexpectedly (AnnotationsTest)") =~ "Expected to fail, but passed."

    infos =
      for [_, name, info] <- Regex.scan(~r/\(info=>test (.*?)=>(%\{.*\})\)/, output), into: %{} do
        {info, []} = Code.eval_string(info)
        {name, info}
      end

    feature = %{type: "feature", description: "checkout"}
    suite = %{type: "suite", description: nil}

    # The body's result.
    assert %{status: :failed, expected_status: :failed, annotations: annotations} =
             infos["known bugs fails as expected"]

    assert annotations == [
             feature,
             suite,
             %{type: "fail", description: nil},
             %{type: "issue", description: "https://example.com/1"}
           ]

    assert %{status: :passed, expected_status: :failed} = infos["known bugs passes unexpectedly"]

    assert infos["known bugs passes unexpectedly"].annotations == [
             feature,
             suite,
             %{type: "fail", description: "fixed meanwhile"}
           ]

    assert %{status: :passed, expected_status: :passed, annotations: [^feature]} =
             infos["passes with a false condition"]

    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))
    assert %{"expected" => 2, "unexpected" => 1} = report["stats"]
    [%{"suites" => [%{"specs" => [expected, unexpected]}], "specs" => [plain]}] = report["suites"]

    assert %{
             "ok" => true,
             "tests" => [%{"status" => "expected", "expectedStatus" => "failed", "results" => [result]} = test]
           } =
             expected

    assert %{"status" => "failed", "errors" => [%{"message" => message}]} = result
    assert message =~ "on purpose"
    # Under `trace: :retain_on_failure`, an expected failure keeps no trace; its error-context.md is written.
    assert Enum.map(result["attachments"], & &1["name"]) == ["error-context"]

    assert test["annotations"] == [
             %{"type" => "feature", "description" => "checkout"},
             %{"type" => "suite"},
             %{"type" => "fail"},
             %{"type" => "issue", "description" => "https://example.com/1"}
           ]

    assert result["annotations"] == test["annotations"]

    # Upstream's result of an unexpected pass: `passed`, no errors.
    assert %{
             "ok" => false,
             "tests" => [%{"status" => "unexpected", "expectedStatus" => "failed", "results" => [result]}]
           } =
             unexpected

    assert %{"status" => "passed", "errors" => [], "attachments" => [%{"name" => "trace", "path" => trace}]} = result
    refute Map.has_key?(result, "error")

    [context_options | _] = String.split(trace_text(trace), "\n")

    assert JSON.decode!(context_options)["annotations"] == [
             %{"type" => "feature", "description" => "checkout"},
             %{"type" => "suite"},
             %{"type" => "fail", "description" => "fixed meanwhile"}
           ]

    assert %{"tests" => [%{"status" => "expected", "expectedStatus" => "passed", "annotations" => [_feature]}]} = plain
  end

  # The truth table of `Test.fail/2` (and a plain test): body × timeout (none, in the body, in its
  # end-of-body screenshots, or ExUnit's kill there) × `on_exit`, to ExUnit's verdict, `info/1`'s
  # `status` and `expected_status`, the artifacts (`trace: :retain_on_failure` keeps the trace of
  # a failure) and the JSON report's outcome. The timeouts and kills come at a known point
  # (`FailTable.when_blocked/3`), no timer decides their order. The status is the first failure's, as upstream's
  # `_failWithError`: a body that failed stays `:failed` when the timeout comes in its screenshots
  # (and the test of `Test.fail/2` passes). A timeout after the screenshots can't come: the end
  # of the body settles it (`Playwright.Test.Recorder.settle/1`). ExUnit fails a test iff its
  # artifacts are kept and its outcome is `unexpected`.
  @fail_table [
    # {title, ExUnit, status, expected_status}
    {"fail: body fails", :passed, :failed, :failed},
    {"fail: body fails, on_exit fails", :failed, :failed, :failed},
    {"fail: body passes", :failed, :passed, :failed},
    {"fail: body passes, on_exit fails", :failed, :failed, :failed},
    {"fail: body soft-fails", :passed, :failed, :failed},
    {"fail: body soft-fails, on_exit fails", :failed, :failed, :failed},
    {"fail: times out in the body", :failed, :timed_out, :failed},
    {"fail: times out in the body, rescued, soft-fails", :failed, :timed_out, :failed},
    {"fail: body fails, times out in its screenshots", :passed, :failed, :failed},
    {"fail: body soft-fails, times out in its screenshots", :passed, :failed, :failed},
    {"fail: body passes, times out in its screenshots", :failed, :timed_out, :failed},
    {"plain: body passes", :passed, :passed, :passed},
    {"plain: body fails", :failed, :failed, :passed},
    {"plain: body passes, on_exit fails", :failed, :failed, :passed},
    {"plain: body passes, times out in its screenshots", :failed, :timed_out, :passed},
    {"plain: body fails, times out in its screenshots", :failed, :failed, :passed},
    {"fail: body fails, killed in its screenshots", :failed, :timed_out, :failed},
    {"fail: body soft-fails, times out, then killed in its screenshots", :failed, :timed_out, :failed}
  ]

  test "Test.fail's truth table: ExUnit's verdict, status, artifacts and outcome agree", %{tmp_dir: tmp_dir} do
    child = start("fail_table", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)

    infos =
      for [_, name, info] <- Regex.scan(~r/\(row=>test (.*?)=>(%\{.*\})\)/, output), into: %{} do
        {info, []} = Code.eval_string(info)
        {name, info}
      end

    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))
    tests = for file <- report["suites"], spec <- file["specs"], into: %{}, do: {spec["title"], hd(spec["tests"])}

    rows =
      for {title, _exunit, _status, _expected_status} <- @fail_table do
        failed? = output =~ ~r/\d+\) test #{Regex.escape(title)} \(/

        # A row missing from the report or the output fails the comparison below, readably.
        case {tests[title], infos[title]} do
          {%{"status" => outcome, "results" => [result]}, %{status: status, expected_status: expected_status}} ->
            trace? = "trace" in Enum.map(result["attachments"], & &1["name"])
            {title, if(failed?, do: :failed, else: :passed), status, expected_status, trace?, outcome}

          {test, info} ->
            {title, :missing, json: test, info: info}
        end
      end

    expected =
      for {title, exunit, status, expected_status} <- @fail_table,
          do:
            {title, exunit, status, expected_status, exunit == :failed,
             if(exunit == :failed, do: "unexpected", else: "expected")}

    assert rows == expected

    # The timeout in the screenshots: its error in the trace, and next to the body's error (in
    # ExUnit's output and the result's errors).
    %{"results" => [result]} = tests["plain: body passes, times out in its screenshots"]
    [trace] = for %{"name" => "trace", "path" => path} <- result["attachments"], do: path

    errors = for event <- trace_events(trace), event["type"] == "error", do: event
    assert Enum.any?(errors, &(&1["message"] =~ "Test timeout of 60000ms exceeded."))

    %{"results" => [result]} = tests["plain: body fails, times out in its screenshots"]
    messages = Enum.map(result["errors"], & &1["message"])
    assert Enum.any?(messages, &(&1 =~ "unexpected"))
    assert Enum.any?(messages, &(&1 =~ "Test timeout of 60000ms exceeded."))
  end

  test "Test.fail: a timeout isn't inverted and keeps its artifacts, a later teardown failure is reported",
       %{tmp_dir: tmp_dir} do
    child = start("annotations_edges", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    assert ChildProcess.output(child) =~ ~r"2 tests, 2 failures|Result: 0/2 passed"

    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))
    specs = for file <- report["suites"], spec <- file["specs"], into: %{}, do: {spec["title"], hd(spec["tests"])}

    # Past the timeout: `timedOut`, unexpected, and its trace kept under `:retain_on_failure`.
    assert %{"status" => "unexpected", "expectedStatus" => "failed", "results" => [result]} = specs["times out"]
    assert result["status"] == "timedOut"
    assert "trace" in Enum.map(result["attachments"], & &1["name"])

    # The body's expected failure and the later `on_exit` failure, which fails the test.
    assert %{"status" => "unexpected", "results" => [result]} = specs["fails in teardown too"]
    messages = Enum.map_join(result["errors"], "\n", & &1["message"])
    assert messages =~ "expected"
    assert messages =~ "teardown on purpose"
  end

  test "the test's stdout: in its trace and its JSON result, still printed; capture_io and late writers work",
       %{tmp_dir: tmp_dir} do
    child = start("stdout", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"1 test, 0 failures|Result: 1 passed"
    # Still printed where ExUnit prints, but what `capture_io` captured.
    assert output =~ "hello\nno newlinefrom a task\nünïcode\n"
    refute output =~ "captured"
    # The agent the test started is led by the former group leader again, and writes.
    assert output =~ "(late=>written)"
    assert output =~ "(agent=>true)"

    chunks = ["hello\n", "no newline", "from a task\n", "ünïcode\n"]
    report = JSON.decode!(File.read!(Path.join(tmp_dir, "report.json")))
    [%{"specs" => [%{"tests" => [%{"results" => [result]}]}]}] = report["suites"]
    assert result["stdout"] == Enum.map(chunks, &%{"text" => &1})
    assert result["stderr"] == []

    [%{"name" => "trace", "path" => trace}] = result["attachments"]

    events =
      for line <- String.split(trace_text(trace), "\n"),
          event = JSON.decode!(line),
          event["type"] == "stdout",
          do: event

    assert Enum.map(events, & &1["text"]) == chunks
    assert Enum.all?(events, &is_number(&1["timestamp"]))
  end

  test "retry modes: a test under --failed is a retry, its trace, video and screenshot by its mode",
       %{tmp_dir: tmp_dir} do
    output_dir = Path.join(tmp_dir, "test-results")

    # The files of each test's dir of the run, `retry` its suffix.
    run = fn args, retry ->
      child = start("retry_modes", tmp_dir, args)
      assert ChildProcess.exit_code(child, 60_000) == 0
      suffix = if retry > 0, do: "-retry#{retry}", else: ""

      for name <- ["first-retry", "all-retries", "first-failure", "failure-and-retries", "failure-and-retries-passing"],
          into: %{} do
        dir = Enum.find(File.ls!(output_dir), &(&1 =~ ~r/^support-test_runner_impl-#{name}-[0-9a-f]{5}#{suffix}$/))
        {name, if(dir, do: output_dir |> Path.join(dir) |> File.ls!() |> Enum.sort())}
      end
    end

    artifacts = ["trace.zip", "video.webm"]

    assert run.([], 0) == %{
             "first-retry" => ["error-context.md"],
             "all-retries" => ["error-context.md"],
             "first-failure" => ["error-context.md", "test-failed-1.png" | artifacts],
             "failure-and-retries" => ["error-context.md" | artifacts],
             "failure-and-retries-passing" => nil
           }

    assert run.(["failed"], 1) == %{
             "first-retry" => artifacts,
             "all-retries" => artifacts,
             "first-failure" => ["error-context.md"],
             "failure-and-retries" => artifacts,
             "failure-and-retries-passing" => nil
           }
  end

  test "pooled drivers: one per options and scope, back idle at its end, stopped after a failure (setup_all's too)",
       %{tmp_dir: tmp_dir} do
    {output, report} = report(start("modules", tmp_dir))
    assert output =~ ~r"18 tests, 1 failure, 3 invalid|Result: 14/15 passed, 3 invalid"

    assert report.holds == 0
    # Not the failed module's, nor the failed `setup_all`s'; each parameter set's own (a driver has
    # one label).
    assert report.free == [:param_1, :param_2, :ten, :ten, :two_a, :two_b]
    # Ten tests and two browser options of one module: a worker each.
    assert report.drivers.ten == 2
    assert report.scopes.ten == 1
  end

  test "max_failures: a module still running is released", %{tmp_dir: tmp_dir} do
    {output, report} = report(start("max_failures", tmp_dir))
    assert output =~ "--max-failures reached, aborting test suite"
    assert report.holds == 0
    assert report.free == [:held]
  end

  test "a test's setup racing the pool's start waits for its init", %{tmp_dir: tmp_dir} do
    child = start("pool_start", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    assert ChildProcess.output(child) =~ ~r"1 test, 0 failures|Result: 1 passed"
  end

  test "a test fails at its end with the snapshots it wrote, all errors reported, also when killed", %{tmp_dir: tmp_dir} do
    child = start("soft_errors", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"4 tests, 4 failures|Result: 0/4 passed"

    snapshots = Path.join(tmp_dir, "snapshots/support/test_runner_impl.exs-snapshots")
    platform = Atom.to_string(elem(:os.type(), 1))

    assert Enum.sort(File.ls!(snapshots)) ==
             [
               "fails-after-writing-one-1.aria.yml",
               "is-killed-after-writing-one-1.aria.yml",
               "two-#{platform}.png",
               "two.aria.yml",
               "writes-a-snapshot-1.aria.yml"
             ]

    # The matcher's line; ExUnit numbers several failures.
    one = failure(output, "test writes a snapshot (SoftErrorsTest)")
    assert one =~ ~r"\*\* \(RuntimeError\) A snapshot doesn't exist at .*writes-a-snapshot-1.aria.yml, writing actual."

    assert one =~
             ~r"code: Expect.to_match_aria_snapshot!\(page\)\n +stacktrace:\n +test/support/test_runner_impl.exs:\d+: \(test\)"

    refute one =~ "Failure #"

    two = failure(output, "test writes two (SoftErrorsTest)")
    assert two =~ ~r"Failure #1\n +\*\* \(RuntimeError\) A snapshot doesn't exist at .*two.aria.yml, writing actual."

    assert two =~
             ~r"Failure #2\n +\*\* \(RuntimeError\) A snapshot doesn't exist at .*two-#{platform}.png, writing actual."

    three = failure(output, "test fails after writing one (SoftErrorsTest)")

    assert three =~
             ~r"Failure #1\n +\*\* \(RuntimeError\) A snapshot doesn't exist at .*fails-after-writing-one-1.aria.yml"

    assert three =~ ~r"Failure #2\n +on purpose"

    # `error-context.md` has each error.
    output_dir = Path.join(tmp_dir, "test-results")
    [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ "writes-two"))
    error_context = File.read!(Path.join([output_dir, dir, "error-context.md"]))

    assert error_context =~
             ~r"RuntimeError: A snapshot doesn't exist at .*two.aria.yml.*RuntimeError: A snapshot doesn't exist at .*two-#{platform}.png"s

    # Killed past its timeout: ExUnit reported the timeout only, `error-context.md` has the
    # snapshot it wrote too.
    [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ "is-killed"))
    error_context = File.read!(Path.join([output_dir, dir, "error-context.md"]))

    assert error_context =~
             ~r"RuntimeError: A snapshot doesn't exist at .*is-killed-after-writing-one-1.aria.yml.*killed"s
  end

  test "a soft matcher's failure: the body continues, the test fails at its end with all its errors",
       %{tmp_dir: tmp_dir} do
    child = start("soft", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"3 tests, 2 failures|Result: 1/3 passed"
    assert output =~ "(continued=>true)"

    # The matcher's line, as a hard failure's.
    one = failure(output, "test continues after a soft failure (SoftTest)")
    assert one =~ ~r"\*\* \(Playwright.ExpectError\) expect\(locator\).toHaveText\(expected\) failed"
    assert one =~ ~s(Expected: "Uno")
    assert one =~ ~r"code: assert :ok = heading \|> Expect.soft\(\) \|> Expect.to_have_text!\(\"Uno\", timeout: 100\)"
    refute one =~ "Failure #"

    two = failure(output, "test soft failures, then a hard one (SoftTest)")
    assert two =~ ~r"Failure #1\n +\*\* \(Playwright.ExpectError\) expect\(locator\).toHaveText\(expected\) failed"

    assert two =~
             ~r"Failure #2\n +\*\* \(Playwright.ExpectError\) expect\(locator\).not.toHaveText\(expected\) failed"

    assert two =~ ~r"Failure #3\n +\*\* \(Playwright.ExpectError\) expect\(locator\).toHaveText\(expected\) failed"
    assert two =~ ~s(Expected: "Deux")
  end

  test "a boxed step fails at its call site, a failed assert is a step, traced", %{tmp_dir: tmp_dir} do
    child = start("steps", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"6 tests, 6 failures|Result: 0/6 passed"

    script = Path.join([__DIR__, "..", "..", "support", "test_runner_impl.exs"]) |> File.read!() |> String.split("\n")
    line = fn marker -> Enum.find_index(script, &(&1 =~ marker)) + 2 end

    boxed = failure(output, "test fails in a boxed step (StepsTest)")
    assert boxed =~ "** (RuntimeError) cannot log in"
    # The boxed step's call site, not the frames inside it.
    assert boxed =~ "test/support/test_runner_impl.exs:#{line.("(the boxed call)")}:"
    refute boxed =~ "test/support/test_runner_impl.exs:#{line.("(inside the boxed step)")}:"

    trace_events = fn name ->
      output_dir = Path.join(tmp_dir, "test-results")
      [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ name))
      {:ok, files} = :zip.unzip(String.to_charlist(Path.join([output_dir, dir, "trace.zip"])), [:memory])
      {_, trace} = List.keyfind(files, ~c"test.trace", 0)
      for event <- String.split(trace, "\n"), do: JSON.decode!(event)
    end

    events = trace_events.("fails-in-a-boxed-step")
    # Then the attach step of `error-context.md`.
    [outer, log_in, attach] = for %{"type" => "before"} = event <- events, do: event
    assert %{"method" => "test.attach", "title" => ~s(Attach "error-context")} = attach
    assert %{"title" => "outer", "method" => "test.step"} = outer
    assert %{"title" => "log in", "parentId" => parent_id} = log_in
    assert parent_id == outer["callId"]

    # Both steps failed with the boxed error, and so did the test.
    for %{"type" => "after", "error" => error} <- events,
        do:
          assert(
            error["stack"] =~
              ~r"^RuntimeError: cannot log in\n    at .*test_runner_impl.exs:#{line.("(the boxed call)")}:"
          )

    assert [%{"message" => "RuntimeError: cannot log in", "stack" => [frame | _]}] =
             for(%{"type" => "error"} = event <- events, do: event)

    assert frame["line"] == line.("(the boxed call)")

    # ExUnit's failure, and an expect step before the test's error.
    failed = failure(output, "test fails in an assert (StepsTest)")
    assert failed =~ "Assertion with == failed\n     code:  assert value + 1 == 3\n     left:  2\n     right: 3"
    assert failed =~ "test/support/test_runner_impl.exs:#{line.("(the failing assert)")}: (test)"

    events = trace_events.("fails-in-an-assert")
    [passed, failed, %{"method" => "test.attach"}] = for %{"type" => "before"} = event <- events, do: event

    assert %{
             "title" => ~s(Expect "assert"),
             "method" => "expect",
             "params" => %{"expression" => "{:ok, value} = {:ok, 1}"}
           } = passed

    assert %{"title" => ~s(Expect "assert"), "subtitle" => "value + 1 == 3", "stack" => [frame | _]} = failed
    assert frame["line"] == line.("(the failing assert)")

    assert [%{"callId" => id, "error" => %{"message" => message}}] =
             for(%{"type" => "after", "error" => _} = e <- events, do: e)

    assert id == failed["callId"]
    assert message =~ "Assertion with == failed"
    assert [%{"message" => ^message}] = for(%{"type" => "error"} = event <- events, do: event)

    assert Enum.find_index(events, &(&1["callId"] == id and &1["type"] == "after")) <
             Enum.find_index(events, &(&1["type"] == "error"))

    # Once, at the test's level: after the steps it failed in, which fail with its error.
    expects = fn events -> for %{"type" => "before", "method" => "expect"} = event <- events, do: event end
    after_of = fn events, %{"callId" => id} -> Enum.find(events, &(&1["type"] == "after" and &1["callId"] == id)) end
    events = trace_events.("fails-in-a-nested-step")
    assert [nested] = expects.(events)
    refute Map.has_key?(nested, "parentId")
    assert %{"params" => %{"expression" => "1 + 1 == 3", "expected" => "3"}, "stack" => [frame | _]} = nested
    assert frame["line"] == line.("(the nested assert)")
    message = after_of.(events, nested)["error"]["message"]
    assert message =~ "Assertion with == failed"

    for %{"type" => "before", "title" => title} = step <- events,
        title in ["outer", "inner"],
        do: assert(after_of.(events, step)["error"]["message"] == message)

    # Raised again from a rescue (its own stacktrace: there), or reraised; an assert the rescue
    # rescues itself is none.
    assert [again] = expects.(trace_events.("fails-raised-again"))
    assert %{"params" => %{"expression" => "1 == 2", "expected" => "2"}, "stack" => [frame | _]} = again
    assert frame["line"] == line.("(raised again)")
    assert [reraised] = expects.(trace_events.("fails-reraised"))
    assert %{"params" => %{"expression" => "1 == 2"}, "stack" => [frame | _]} = reraised
    assert frame["line"] == line.("(the reraised assert)")

    # A message's, by its own `try`, in its step: once.
    events = trace_events.("with-a-message")
    assert [messaged] = expects.(events)
    assert %{"title" => "never", "parentId" => parent_id, "stack" => [frame | _]} = messaged
    assert parent_id == Enum.find(events, &(&1["title"] == "outer"))["callId"]
    assert frame["line"] == line.("(the message assert)")
  end

  test "config assert_steps: false: ExUnit's assert, no steps; a module's use assert_steps: true wins",
       %{tmp_dir: tmp_dir} do
    child = start("assert_steps", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"2 tests, 2 failures|Result: 0/2 passed"
    assert output =~ "(config_off=>[macro: ExUnit.Assertions])"
    assert output =~ "(use_on=>[macro: Playwright.Test.Assertions])"

    expects = fn name ->
      output_dir = Path.join(tmp_dir, "test-results")
      [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ name))
      {:ok, files} = :zip.unzip(String.to_charlist(Path.join([output_dir, dir, "trace.zip"])), [:memory])
      {_, trace} = List.keyfind(files, ~c"test.trace", 0)
      events = for event <- String.split(trace, "\n"), do: JSON.decode!(event)
      for %{"type" => "before", "method" => "expect"} = event <- events, do: event["params"]["expression"]
    end

    assert expects.("config-off") == []
    assert expects.("use-on") == ["1 + 1 == 2", "Process.get(:not_set, 1) == 2"]
  end

  test "a test past its timeout: a hanging Playwright call fails with the call log, other code as ExUnit's",
       %{tmp_dir: tmp_dir} do
    child = start("timeouts", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"3 tests, 3 failures|Result: 0/3 passed"

    output_dir = Path.join(tmp_dir, "test-results")
    [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ "hangs-in-a-Playwright-call"))
    dir = Path.join(output_dir, dir)
    files = File.ls!(dir)
    assert "trace.zip" in files
    error_context = File.read!(Path.join(dir, "error-context.md"))

    # Under load the close can miss its margin and ExUnit's kill wins (a known difference, see
    # docs/architecture.md): either way the test fails at its timeout.
    case timed_out(failure(output, "test hangs in a Playwright call (TimeoutsTest)")) do
      {:ours, hangs} ->
        assert hangs =~ ~r"Call log:\n.*waiting for locator\('#never'\)"
        assert "test-failed-1.png" in files
        assert error_context =~ "Test timeout of 3000ms exceeded."
        assert error_context =~ ~s(heading "Hangs")

      :exunit ->
        # The trace keeps the hung call with its log: the recorder writes it, which ExUnit doesn't kill.
        assert trace_text(Path.join(dir, "trace.zip")) =~ "waiting for locator('#never') to be visible"
        assert error_context =~ "The test process was killed"
    end

    sleeps = failure(output, "test hangs elsewhere (TimeoutsTest)")
    assert sleeps =~ "** (ExUnit.TimeoutError) test timed out after 3000ms"

    # Failed at its timeout after a slow setup. That the deadline counts the setup before the
    # registration is `Playwright.Test.TimeoutsSlowSetupTest`'s.
    assert timed_out(failure(output, "test hangs in a Playwright call after a slow setup (SlowSetupTest)"))
  end

  test "an error in a listener or route handler stops the test at once, with its failure's artifacts",
       %{tmp_dir: tmp_dir} do
    started = System.monotonic_time(:millisecond)
    child = start("interrupt", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    # The whole run, teardowns included, under the tests' timeout (45 s): none hung.
    assert System.monotonic_time(:millisecond) - started < 40_000
    output = ChildProcess.output(child)
    assert output =~ ~r"4 tests, 4 failures|Result: 0/4 passed"
    # Each ended well under its timeout, which it would hang until.
    durations = for [_, ms] <- Regex.scan(~r/\(duration=>(\d+)\)/, output), do: String.to_integer(ms)
    assert length(durations) == 4
    assert Enum.max(durations) < 15_000
    refute output =~ "TimeoutError"
    refute output =~ "Test timeout"

    dialog = failure(output, "test fails in a dialog listener (InterruptDialogTest)")
    assert dialog =~ ~r"\*\* \(EXIT from #PID<[0-9.]+>\) an exception was raised:\n\s+Assertion with == failed"
    assert dialog =~ ~S|code:  assert Playwright.Dialog.message(dialog) == "expected"|
    assert length(String.split(dialog, "Assertion with == failed")) == 2

    route = failure(output, "test fails in a route handler (InterruptTest)")
    assert route =~ "** (RuntimeError) route boom"

    # The soft error recorded before the listener's, then that one: each once.
    soft = failure(output, "test fails softly, then in a console listener (InterruptTest)")
    assert soft =~ ~r"\*\* \(EXIT from #PID<[0-9.]+>\) an exception was raised:\n\s+\*\* \(ExUnit.MultiError\)"
    assert [_, after_soft] = String.split(soft, "toHaveText(expected) failed")
    assert [_, _] = String.split(after_soft, "** (RuntimeError) after soft boom")
    [dir] = Path.join(tmp_dir, "test-results") |> File.ls!() |> Enum.filter(&(&1 =~ "then-in-a-console-listener"))
    soft_context = File.read!(Path.join([tmp_dir, "test-results", dir, "error-context.md"]))
    assert [_, after_soft] = String.split(soft_context, "toHaveText(expected) failed")
    assert [_] = Regex.scan(~r/^RuntimeError: after soft boom$/m, after_soft)

    # Its failure's artifacts, from the teardown, the error once.
    console = failure(output, "test fails in a console listener (InterruptTest)")
    assert console =~ ~S|code:  assert Playwright.ConsoleMessage.text(message) == "expected"|
    output_dir = Path.join(tmp_dir, "test-results")
    [dir] = output_dir |> File.ls!() |> Enum.filter(&(&1 =~ "fails-in-a-console-listener"))
    assert Enum.sort(File.ls!(Path.join(output_dir, dir))) == ["error-context.md", "test-failed-1.png", "trace.zip"]
    error_context = File.read!(Path.join([output_dir, dir, "error-context.md"]))
    assert length(String.split(error_context, "```\nExUnit.AssertionError: Assertion with == failed")) == 2
    # The listener's frame (its `assert` is no tail call, `Playwright.Test.Assertions.assert/1`): its source.
    assert error_context =~ ~r/^> \d+ \| .*Page.on\(page, :console, fn message -> assert/m
    assert error_context =~ ~s(heading "Logs")
    {:ok, zip} = :zip.unzip(String.to_charlist(Path.join([output_dir, dir, "trace.zip"])), [:memory])
    {_, trace} = List.keyfind(zip, ~c"test.trace", 0)

    assert [%{"message" => "ExUnit.AssertionError: Assertion with == failed" <> _}] =
             for(event <- String.split(trace, "\n"), %{"type" => "error"} = event <- [JSON.decode!(event)], do: event)
  end

  test "--trace: no test timeout, so no timer, and no setup_all timeout", %{tmp_dir: tmp_dir} do
    child = start("trace", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    assert ChildProcess.output(child) =~ ~r"2 tests, 0 failures|Result: 2 passed"
  end

  # Upstream's `beforeAll` hook gets the test timeout, `"beforeAll" hook timeout of 30000ms
  # exceeded.` (`workerMain.ts` `_runAllHooksForSuite`, `timeoutManager.ts`).
  test "a setup_all past its module's timeout fails with upstream's beforeAll message, renamed, and its stack", %{
    tmp_dir: tmp_dir
  } do
    child = start("setup_all_timeout", tmp_dir)
    assert ChildProcess.exit_code(child, 60_000) == 0
    output = ChildProcess.output(child)
    assert output =~ ~r"5 tests, 0 failures, 2 invalid|Result: 3 passed, 2 invalid"

    for {module, timeout, frame} <- [
          {"SetupAllSleepsTest", 1000, "Process.sleep/1"},
          # Its stack: in the wait, or in the context or page on a slow browser.
          {"SetupAllHangsTest", 6000, nil}
        ] do
      setup_all = failure(output, "#{module}: failure on setup_all callback, all tests have been invalidated")
      assert setup_all =~ ~s[** (RuntimeError) "setup_all" hook timeout of #{timeout}ms exceeded.]
      if frame, do: assert(setup_all =~ frame)
    end
  end

  defp alive(processes) do
    {out, 0} = System.cmd("ps", ["-A", "-o", "pid=,lstart="])
    running = MapSet.new(String.split(out, "\n", trim: true), &String.trim/1)
    Enum.filter(processes, fn {pid, _command, start} -> "#{pid} #{start}" in running end)
  end

  # [{pid, command, start}] of the processes below `root`.
  defp descendants(root) do
    {out, 0} = System.cmd("ps", ["-A", "-ww", "-o", "pid=,ppid=,lstart=,command="])

    processes =
      for line <- String.split(out, "\n", trim: true),
          [pid, ppid | rest] = String.split(line, " ", trim: true),
          {start, command} = Enum.split(rest, 5),
          do: {String.to_integer(pid), String.to_integer(ppid), Enum.join(start, " "), Enum.join(command, " ")}

    collect(Enum.group_by(processes, &elem(&1, 1)), [root])
  end

  defp collect(_children, []), do: []

  defp collect(children, [pid | rest]) do
    kids = Map.get(children, pid, [])

    Enum.map(kids, fn {kid, _, start, command} -> {kid, command, start} end) ++
      collect(children, Enum.map(kids, &elem(&1, 0)) ++ rest)
  end

  # A test failed at its 3 s timeout: with our message, or ExUnit's when its kill won.
  defp timed_out(block) do
    cond do
      block =~ "Test timeout of 3000ms exceeded." and not (block =~ "ExUnit.TimeoutError") -> {:ours, block}
      block =~ "** (ExUnit.TimeoutError) test timed out after 3000ms" -> :exunit
      true -> flunk("not failed at its timeout:\n" <> block)
    end
  end

  # The events of each `.trace` file of `zip`.
  defp trace_events(zip) do
    {:ok, files} = :zip.unzip(String.to_charlist(zip), [:memory])

    for {name, data} <- files,
        String.ends_with?(to_string(name), ".trace"),
        line <- String.split(data, "\n", trim: true),
        do: JSON.decode!(line)
  end

  defp trace_text(zip) do
    {:ok, files} = :zip.unzip(String.to_charlist(zip), [:memory])
    for {name, data} <- files, String.ends_with?(to_string(name), ".trace"), into: "", do: data
  end

  # A failure's block in ExUnit's output: up to the next failure, the progress dots or the summary
  # (a passing test's dot may follow it directly).
  defp failure(output, title) do
    [_, block] =
      Regex.run(~r/#{Regex.escape(title)}\n(.*?)(?=\n\n+(?: +\d+\) test |[.*]|Finished |Result: )|\n*\z)/s, output)

    block
  end
end
