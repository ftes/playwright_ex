defmodule Playwright.Test.SnapshotsTest do
  # Snapshot names of `Playwright.Test` tests (upstream's `testInfo._resolveSnapshotPaths`),
  # their outputs in the test's output dir, and a written snapshot as the test's error. How the
  # errors fail a test: `Playwright.Test.EndToEndTest`.
  # `config :playwright, :test` is global.
  use Playwright.Case, async: false

  import ExUnit.CaptureIO

  alias Playwright.Expect
  alias Playwright.ExpectError
  alias Playwright.Page
  alias Playwright.Test.Results
  alias Playwright.Test.TestInfo

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    put_config(snapshot_dir: tmp_dir)
    [snapshots: Path.join(tmp_dir, "playwright/test/snapshots_test.exs-snapshots"), platform: platform()]
  end

  defp put_config(config) do
    previous = Application.get_env(:playwright, :test)
    Application.put_env(:playwright, :test, Keyword.merge(previous, config))
    on_exit(fn -> Application.put_env(:playwright, :test, previous) end)
  end

  defp platform do
    case :os.type() do
      {:win32, _} -> "win32"
      {_family, name} -> Atom.to_string(name)
    end
  end

  # Runs `fun` in a process of no test.
  defp outside_test(fun) do
    Task.async(fn ->
      Process.delete(:"$callers")
      fun.()
    end)
    |> Task.await(:infinity)
  end

  test "upstream's default templates", %{snapshots: snapshots, platform: platform} do
    assert Test.snapshot_path("home.png", kind: :screenshot) == Path.join(snapshots, "home-#{platform}.png")
    assert Test.snapshot_path("home.png") == Path.join(snapshots, "home-#{platform}.png")
    assert Test.snapshot_path("body.aria.yml", kind: :aria) == Path.join(snapshots, "body.aria.yml")
    # Sanitized, as upstream's single name.
    assert Test.snapshot_path("a b/c?.png", kind: :screenshot) == Path.join(snapshots, "a-b-c--#{platform}.png")
    # Segments are not sanitized, as upstream's `snapshotPath(...name)`.
    assert Test.snapshot_path(["a b", "c.png"], kind: :screenshot) == Path.join(snapshots, "a b/c-#{platform}.png")

    assert_raise ArgumentError, ~r/unknown kind "other"/, fn -> Test.snapshot_path("a.png", kind: :other) end
    assert_raise ArgumentError, ~r/unknown option path, /, fn -> Test.snapshot_path("a.png", path: "x") end
  end

  test "the template's tokens", %{tmp_dir: tmp_dir, platform: platform} do
    put_config(
      snapshot_path_template:
        "{snapshotDir}/{testFileDir}/{testFileBaseName}/{testName}/{arg}{-projectName}{-platform}{ext}|" <>
          "{testDir}|{testFilePath}|{testFileName}"
    )

    assert Test.snapshot_path("home.png") ==
             Path.join(tmp_dir, "playwright/test/snapshots_test/the-template-s-tokens/home-#{platform}.png") <>
               "|#{File.cwd!()}/test|playwright/test/snapshots_test.exs|snapshots_test.exs"

    # The matcher's own template wins.
    expect = Application.get_env(:playwright, :test)[:expect]
    put_config(expect: Keyword.put(expect, :to_match_aria_snapshot, path_template: "{arg}{ext}"))

    assert Test.snapshot_path("body.aria.yml", kind: :aria) == Path.join(File.cwd!(), "body.aria.yml")
  end

  test "{projectName} and {-projectName}: the project's name, sanitized", %{tmp_dir: tmp_dir} do
    put_config(snapshot_path_template: "{snapshotDir}/{projectName}/{arg}{-projectName}{ext}")
    this = %{TestInfo.current() | project_name: TestInfo.project_name(Test.parameters(name: "Mobile Safari"))}

    assert TestInfo.snapshot_path(this, "home.png", "screenshot") ==
             Path.join(tmp_dir, "Mobile-Safari/home-Mobile-Safari.png")
  end

  test "a test file outside test/ resolves against it, as upstream's path.relative(testDir, file)",
       %{tmp_dir: tmp_dir, platform: platform} do
    this = %{TestInfo.current() | file: Path.join(File.cwd!(), "integration/checkout_test.exs")}

    assert TestInfo.snapshot_path(this, "home.png", "screenshot") ==
             Path.expand("../integration/checkout_test.exs-snapshots/home-#{platform}.png", tmp_dir)
  end

  test "anonymous snapshots are numbered per test and kind, named ones per name", %{platform: platform} do
    this = TestInfo.current()
    resolve = &TestInfo._resolve_snapshot_paths(this, &1, &2, "updateSnapshotIndex")

    # The output path trimmed to 60 characters (`trimLongString`), then sanitized.
    assert %{absoluteSnapshotPath: first, relativeOutputPath: output} = resolve.("screenshot", nil)
    assert output =~ ~r/^anonymous-snapshots-are-nu-[0-9a-f]{5}-kind-named-ones-per-name-1\.png$/

    assert Path.basename(first) ==
             "anonymous-snapshots-are-numbered-per-test-and-kind-named-ones-per-name-1-#{platform}.png"

    assert Path.basename(resolve.("screenshot", nil).absoluteSnapshotPath) =~ ~r/name-2-#{platform}\.png$/
    assert Path.basename(resolve.("aria", nil).absoluteSnapshotPath) =~ ~r/name-1\.aria\.yml$/

    # The same file, other outputs.
    assert %{absoluteSnapshotPath: path, relativeOutputPath: "a.png"} = resolve.("screenshot", "a.png")
    assert %{absoluteSnapshotPath: ^path, relativeOutputPath: "a-1.png"} = resolve.("screenshot", "a.png")
  end

  test "a missing snapshot is written where its name resolves, as the test's error",
       %{page: page, snapshots: snapshots} do
    Page.set_content!(page, "<h1>title</h1>")

    assert :ok = Expect.to_match_aria_snapshot(page)
    assert :ok = Expect.to_have_screenshot(page, name: "home.png")

    aria = Path.join(snapshots, "a-missing-snapshot-is-written-where-its-name-resolves-as-the-test-s-error-1.aria.yml")
    assert File.read!(aria) == ~s(- heading "title" [level=1])
    screenshot = Test.snapshot_path("home.png", kind: :screenshot)
    assert File.exists?(screenshot)

    assert [
             {:error, %RuntimeError{message: first}, [{__MODULE__, _, _, _} | _]},
             {:error, %RuntimeError{message: second}, _}
           ] =
             TestInfo.take_errors(self())

    assert first == "A snapshot doesn't exist at #{Path.relative_to_cwd(aria)}, writing actual."
    assert second == "A snapshot doesn't exist at #{screenshot}, writing actual."
  end

  test "a snapshot of segments is written where snapshot_path/2 resolves them", %{page: page} do
    Page.set_content!(page, "<h1>segments</h1>")
    assert :ok = Expect.to_have_screenshot(page, name: ["a", "b.png"])
    assert [{:error, %RuntimeError{message: message}, _}] = TestInfo.take_errors(self())
    path = Test.snapshot_path(["a", "b.png"], kind: :screenshot)
    assert message == "A snapshot doesn't exist at #{path}, writing actual."
    assert File.exists?(path)
  end

  test "a snapshot's outputs go to the test's output dir", %{page: page} do
    Page.set_content!(page, "<h1>expected</h1>")
    path = Test.snapshot_path("home.png", kind: :screenshot)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Page.screenshot!(page))
    Page.set_content!(page, "<h1>actual</h1>")

    assert {:error, %ExpectError{matcherResult: result}} =
             Expect.to_have_screenshot(page, name: "home.png", timeout: 1000)

    dir = Test.info().output_dir
    assert result.expected == path
    assert result.actual == Path.join(dir, "home-actual.png")
    assert result.diff == Path.join(dir, "home-diff.png")
    assert Enum.all?([result.actual, result.diff, Path.join(dir, "home-expected.png")], &File.exists?/1)
    assert result.message =~ "Snapshot: home.png"
  end

  test "outside a test: the path option, and a written snapshot is printed", %{page: page, tmp_dir: tmp_dir} do
    Page.set_content!(page, "<h1>title</h1>")
    path = Path.join(tmp_dir, "outside.png")

    outside_test(fn ->
      assert {:error, %RuntimeError{message: "toHaveScreenshot() requires the path option"}} =
               Expect.to_have_screenshot(page, name: "home.png")

      assert {:error, %RuntimeError{message: "toMatchAriaSnapshot() requires the expected snapshot or the path option"}} =
               Expect.to_match_aria_snapshot(page)

      assert capture_io(fn -> assert :ok = Expect.to_have_screenshot(page, path: path) end) =~ "writing actual"
    end)

    assert File.exists?(path)
    assert TestInfo.take_errors(self()) == []
  end

  test "an error recorded once the test ended is printed, and leaves no rows" do
    test_info = TestInfo.current()
    {pid, ref} = spawn_monitor(fn -> receive(do: (:exit -> exit(:shutdown))) end)
    this = %{test_info | test_pid: pid}
    :ets.insert(Results.table(), {{:test_info, pid, :info}, this})
    Results.watch(pid, Results.outside())
    error = &{:error, %RuntimeError{message: &1}, []}

    # The end of its body takes the errors; a later one (a Task of the test's) is printed.
    TestInfo._fail_with_error(this, error.("in the body"))
    assert TestInfo.finish(pid) == [error.("in the body")]
    assert capture_io(fn -> TestInfo._fail_with_error(this, error.("after the body")) end) == "after the body\n"

    # Its process ended: the same, also for a matcher's step and snapshot index.
    send(pid, :exit)
    assert_receive {:DOWN, ^ref, :process, ^pid, :shutdown}
    assert Results.result(pid, 5000) == {:failed, [Results.outside()]}

    output =
      capture_io(fn ->
        TestInfo._fail_with_error(this, error.("after the process"))
        TestInfo._resolve_snapshot_paths(this, "screenshot", nil, "updateSnapshotIndex")
        step = TestInfo._add_step(this, %{category: "expect", title: "late"})
        TestInfo.step_complete(step, %{softError: %RuntimeError{message: "late step"}})
      end)

    assert output == "after the process\nlate step\n"
    assert :ets.match_object(Results.table(), {{:test_info, pid, :_}, :_}) == []
  end

  test "a matcher step with attachments that completes after the test finished keeps them" do
    test_info = TestInfo.current()
    {pid, ref} = spawn_monitor(fn -> receive(do: (:exit -> exit(:shutdown))) end)
    test_pid = self()

    # A recorder that hands the trace events to the test.
    tracing =
      spawn_link(fn ->
        Stream.repeatedly(fn ->
          receive do
            {:"$gen_call", from, {:append_trace_event, event}} ->
              send(test_pid, {:trace_event, event})
              GenServer.reply(from, :ok)
          end
        end)
        |> Stream.run()
      end)

    this = test_info |> Map.put(:test_pid, pid) |> Map.put(:_tracing, tracing)
    :ets.insert(Results.table(), {{:test_info, pid, :info}, this})
    Results.watch(pid, Results.outside())

    # The step's row exists when the step completes, but the test has finished: a write of the
    # row drops it again.
    step = TestInfo._add_step(this, %{category: "expect", title: "late"})
    step_id = step.stepId
    assert_receive {:trace_event, %{type: "before", callId: ^step_id}}
    TestInfo.finish(pid)
    expected = %{name: "a-expected.txt", contentType: "text/plain", path: "a.txt"}
    actual = %{name: "a-actual.txt", contentType: "text/plain", path: "a-actual.txt"}
    TestInfo.step_complete(step, %{attachments: [expected, actual]})

    assert TestInfo.attachments(pid) == [expected, actual]
    # Both on the step's trace entry, none a `test.attach` step of its own.
    assert_receive {:trace_event, %{type: "after", callId: ^step_id, attachments: attachments}}
    assert Enum.map(attachments, & &1.name) == ["a-expected.txt", "a-actual.txt"]
    refute_received {:trace_event, %{type: "before", method: "test.attach"}}

    send(pid, :exit)
    assert_receive {:DOWN, ^ref, :process, ^pid, :shutdown}
  end

  test "the name or the path, not both", %{page: page} do
    assert {:error, error} = Expect.to_have_screenshot(page, name: "a.png", path: "a.png")
    assert Exception.message(error) =~ "not both"
    assert {:error, error} = Expect.to_match_aria_snapshot(page, name: "a.aria.yml", path: "a.aria.yml")
    assert Exception.message(error) =~ "not both"
    assert {:error, error} = Expect.to_match_aria_snapshot(page, "- heading", name: "a.aria.yml")
    assert Exception.message(error) =~ "not both"
  end
end
