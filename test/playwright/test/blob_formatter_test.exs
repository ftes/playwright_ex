defmodule Playwright.Test.BlobFormatterTest do
  # `Playwright.Test.BlobFormatter` and `mix playwright.merge_reports`: two partitions of a suite
  # in child BEAMs (`test/support/test_runner_impl.exs`, mode `blob`) each write a blob report,
  # which a third child merges into one HTML and one JSON report; the driver's report app renders
  # the merged one here, in a browser.
  use Playwright.Case, async: true

  alias Playwright.RemoteServer.ChildProcess

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  defp elixir(args, env) do
    child = ChildProcess.start(System.find_executable("elixir"), args, Map.put(env, "PWTEST_UNDER_TEST", nil))
    on_exit(fn -> ChildProcess.stop(child) end)
    assert ChildProcess.exit_code(child, 60_000) == 0, ChildProcess.output(child)
    ChildProcess.output(child)
  end

  defp ebin, do: Path.dirname(:code.which(Playwright))

  defp run_partition(tmp_dir, partition) do
    script = Path.join([__DIR__, "..", "..", "support", "test_runner_impl.exs"])
    dir = Path.join(tmp_dir, "partition-#{partition}")
    args = ["-pa", ebin(), script, "blob", Path.join(dir, "test-results"), System.get_env("BROWSER", "chromium")]
    elixir(args, %{"MIX_TEST_PARTITION" => to_string(partition)})
    Path.join(dir, "blob-report")
  end

  test "the blob version is upstream's at the pin" do
    source = File.read!(Path.join(Playwright.Upstream.ensure!(), "packages/playwright/src/reporters/blob.ts"))
    [_, version] = Regex.run(~r/export const currentBlobReportVersion = (\d+);/, source)
    assert Playwright.Test.BlobFormatter.current_blob_report_version() == String.to_integer(version)
  end

  test "a blob of a newer or an older version is rejected", %{tmp_dir: tmp_dir} do
    for {version, message} <- [{3, "newer version"}, {1, "older version"}] do
      dir = Path.join(tmp_dir, "v#{version}")
      File.mkdir_p!(dir)
      jsonl = JSON.encode!(%{method: "onBlobReportMetadata", params: %{version: version}}) <> "\n"
      {:ok, _} = :zip.create(String.to_charlist(Path.join(dir, "report.zip")), [{~c"report.jsonl", jsonl}])

      assert_raise RuntimeError, ~r/#{message}/, fn ->
        ExUnit.CaptureIO.capture_io(fn -> Playwright.Test.MergeReports.create_merged_report(dir, []) end)
      end
    end
  end

  defp blob_events(zip) do
    {:ok, entries} = :zip.unzip(String.to_charlist(zip), [:memory])
    {_name, jsonl} = List.keyfind(entries, ~c"report.jsonl", 0)
    jsonl |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
  end

  test "an entry name yauzl rejects fails the merge, nothing is written", %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "blobs")
    File.mkdir_p!(dir)
    jsonl = JSON.encode!(%{method: "onBlobReportMetadata", params: %{version: 2}}) <> "\n"

    {:ok, _} =
      :zip.create(String.to_charlist(Path.join(dir, "report.zip")), [
        {~c"a/../../evil.txt", "evil"},
        {~c"report.jsonl", jsonl}
      ])

    assert_raise RuntimeError, "invalid relative path: a/../../evil.txt", fn ->
      ExUnit.CaptureIO.capture_io(fn -> Playwright.Test.MergeReports.create_merged_report(dir, []) end)
    end

    refute File.exists?(Path.join(dir, "evil.txt"))
    refute File.exists?(Path.join(tmp_dir, "evil.txt"))
  end

  # `extractZip`'s "Out of bound path": `resources` in the merge's folder is a symlink out of it, so
  # an entry's folder is outside: the merge fails, nothing is written there.
  test "an entry through a symlink out of the merge's folder fails the merge", %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "blobs")
    outside = Path.join(tmp_dir, "outside")
    File.mkdir_p!(dir)
    File.mkdir_p!(outside)
    File.ln_s!(outside, Path.join(dir, "resources"))
    jsonl = JSON.encode!(%{method: "onBlobReportMetadata", params: %{version: 2}}) <> "\n"

    {:ok, _} =
      :zip.create(String.to_charlist(Path.join(dir, "report.zip")), [
        {~c"resources/a.png", "png"},
        {~c"report.jsonl", jsonl}
      ])

    assert_raise RuntimeError, ~r/Out of bound path/, fn ->
      ExUnit.CaptureIO.capture_io(fn -> Playwright.Test.MergeReports.create_merged_report(dir, []) end)
    end

    assert File.ls!(outside) == []
  end

  test "a failed setup_all fails the shard's run", %{tmp_dir: tmp_dir} do
    alias Playwright.Test.BlobFormatter
    zip = Path.join(tmp_dir, "report.zip")
    {:ok, this} = BlobFormatter.init(blob_formatter_table: :"#{__MODULE__}.#{System.unique_integer([:positive])}")
    this = %{this | _options: %{outputFile: zip}}

    module = %ExUnit.TestModule{
      name: __MODULE__,
      file: __ENV__.file,
      state: {:failed, [{:error, %RuntimeError{message: "setup_all"}, []}]}
    }

    {:noreply, this} = BlobFormatter.handle_cast({:module_finished, module}, this)
    {:noreply, _this} = BlobFormatter.handle_cast({:suite_finished, %{run: 1000, async: 0, load: nil}}, this)

    assert %{"params" => %{"result" => %{"status" => "failed"}}} = List.last(blob_events(zip))
  end

  # An empty `output_dir` or `output_file` is unset, as upstream's truthiness: the default folder,
  # not the working directory, which the formatter clears.
  test "an empty output_dir or output_file is unset" do
    default = {Path.expand("blob-report/report.zip"), Path.expand("blob-report")}
    assert Playwright.Test.BlobFormatter.resolve_output_file(%{outputDir: ""}, "report.zip") == default
    assert Playwright.Test.BlobFormatter.resolve_output_file(%{outputFile: ""}, "report.zip") == default
    assert_raise ArgumentError, ~r/refusing to clear/, fn -> Playwright.Test.SafeFs.clear_folder!(".") end
  end

  # Elixir only: the HTML report's folder, cleared before the report is written, never holds the
  # blobs being merged.
  test "a merge refuses an HTML report folder that holds its blobs or is in their resources", %{tmp_dir: tmp_dir} do
    dir = Path.join(tmp_dir, "all-blob-reports")
    html = &{Playwright.Test.HTMLFormatter, %{_options: %{outputFolder: &1}}}

    for folder <- [dir, tmp_dir] do
      assert_raise ArgumentError, ~r/holds the blobs to merge/, fn ->
        Playwright.Test.MergeReports.check_report_folders!([html.(folder)], dir)
      end
    end

    assert Playwright.Test.MergeReports.check_report_folders!([html.(Path.join(tmp_dir, "playwright-report"))], dir) ==
             :ok

    assert Playwright.Test.MergeReports.check_report_folders!([html.(Path.join(dir, "report"))], dir) == :ok

    # In the merge's resources (the extracted attachments the report copies), also below them or
    # through a symlink.
    resources = Path.join(dir, "resources")
    File.mkdir_p!(resources)
    File.ln_s!(resources, Path.join(tmp_dir, "resources-link"))

    for folder <- [resources, Path.join(resources, "html/report"), Path.join(tmp_dir, "resources-link/report")] do
      assert_raise ArgumentError, ~r/is in the merge's resources/, fn ->
        Playwright.Test.MergeReports.check_report_folders!([html.(folder)], dir)
      end
    end
  end

  # Under `mix test --failed` (`retry` 1) a passing test is `flaky`, as the native reporters
  # have it: also once merged from the blob, which holds that result alone. And the run's timeout
  # is the merged project's.
  test "a test passing in a --failed rerun stays flaky through a blob, the run's timeout its project's", %{
    tmp_dir: tmp_dir
  } do
    alias Playwright.Test.BlobFormatter
    dir = Path.join(tmp_dir, "blobs")

    {:ok, this} =
      BlobFormatter.init(
        blob_formatter_table: :"#{__MODULE__}.#{System.unique_integer([:positive])}",
        only_test_ids: MapSet.new([{__MODULE__, :"test passes"}]),
        timeout: 45_000
      )

    this = %{this | _options: %{outputFile: Path.join(dir, "report.zip")}}

    test = %ExUnit.Test{
      name: :"test passes",
      module: __MODULE__,
      state: nil,
      time: 1000,
      tags: %{file: __ENV__.file, line: __ENV__.line, test_type: :test}
    }

    {:noreply, this} = BlobFormatter.handle_cast({:test_finished, test}, this)
    {:noreply, _this} = BlobFormatter.handle_cast({:suite_finished, %{run: 1000, async: 0, load: nil}}, this)

    json = ExUnit.CaptureIO.capture_io(fn -> Playwright.Test.MergeReports.create_merged_report(dir, ["json"]) end)
    report = JSON.decode!(json)
    assert %{"flaky" => 1, "expected" => 0} = report["stats"]
    # The run's timeout, the project's, as the JSON formatter's.
    assert [%{"timeout" => 45_000}] = report["config"]["projects"]
    assert [%{"specs" => [%{"tests" => [%{"status" => "flaky", "results" => [%{"retry" => 1}]}]}]}] = report["suites"]
  end

  # Two native blobs (`workerIndex` -1, ExUnit has no workers), then an upstream one: the native
  # results keep -1 and use no workers, so the upstream blob's workers start at 0.
  test "native blobs' workerIndex -1 stays, and uses no workers" do
    alias Playwright.Test.MergeReports.WorkerIndexPatcher
    begin = &%{"method" => "onTestBegin", "params" => %{"result" => %{"workerIndex" => &1}}}

    {indices, used} =
      Enum.reduce([[-1, -1], [-1], [0, 1, 0]], {[], 0}, fn blob, {indices, used} ->
        {patcher, patched} =
          Enum.reduce(blob, {WorkerIndexPatcher.new(used), []}, fn index, {patcher, patched} ->
            {patcher, event} = WorkerIndexPatcher.patch_event(patcher, begin.(index))
            {patcher, patched ++ [event["params"]["result"]["workerIndex"]]}
          end)

        {indices ++ [patched], used + WorkerIndexPatcher.used_workers(patcher)}
      end)

    assert indices == [[-1, -1], [-1], [0, 1, 0]]
    assert used == 2
  end

  defmodule RaisingReporter do
    def on_end(_this, _result), do: raise("no report")
    def on_error(this, error), do: this ++ [{:error, error.message}]
  end

  defmodule RecordingReporter do
    def on_end(this, result), do: this ++ [{:end, result}]
    def on_error(this, error), do: this ++ [{:error, error.message}]
  end

  defmodule ConfigReporter do
    def on_configure(_this, config), do: config
    def on_begin(config, _suite), do: {:began_with, config}
    def on_end(this, _result), do: this
  end

  # Upstream's reporters hold the receiver's config object, which its `_onProject` fills in: at
  # `onBegin` theirs has the projects (the HTML reporter's output folder clash check reads them).
  test "the reporters' config has the merged projects at onBegin" do
    receiver = Playwright.Test.TeleReceiver.new([{ConfigReporter, nil}])

    receiver =
      Enum.reduce(
        [
          %{"method" => "onConfigure", "params" => %{"config" => %{"rootDir" => "/r"}}},
          %{"method" => "onProject", "params" => %{"project" => %{"name" => "", "outputDir" => "out", "suites" => []}}},
          %{"method" => "onEnd", "params" => %{"result" => %{"status" => "passed"}}}
        ],
        receiver,
        &Playwright.Test.TeleReceiver.dispatch(&2, &1)
      )

    assert [{ConfigReporter, {:began_with, %{projects: [%{outputDir: "/r/out"}]}}}] = receiver._reporter
  end

  # Upstream's `Multiplexer._wrap`: a reporter that raises keeps its state, the next still gets
  # the call, and every reporter gets the error (`onError`); the merge then returns `failed`.
  test "a reporter that raises doesn't stop the others, and is noted" do
    receiver = Playwright.Test.TeleReceiver.new([{RaisingReporter, []}, {RecordingReporter, []}])
    receiver = Playwright.Test.TeleReceiver.reporters(receiver, &apply(&1, :on_end, [&2, :result]))

    assert receiver._hasReporterErrors

    assert [{RaisingReporter, [{:error, message}]}, {RecordingReporter, [{:end, :result}, {:error, message}]}] =
             receiver._reporter

    assert message =~ "no report"
  end

  # Upstream's `pathPackage` of the blob's `pathSeparator` (merge.ts): `path.win32` for a blob
  # written on Windows. The expected paths are Node's `path.win32.normalize(path.win32.join(...))`.
  test "a Windows blob's paths are joined as path.win32's" do
    win32 = Playwright.Test.MergeReports.resolve_path("\\")

    for {root, relative, joined} <- [
          {"C:\\ci\\test", "foo\\a_test.exs", "C:\\ci\\test\\foo\\a_test.exs"},
          {"C:\\ci\\test", "..\\x\\.\\y.exs", "C:\\ci\\x\\y.exs"},
          {"C:/ci/test", "foo/bar.exs", "C:\\ci\\test\\foo\\bar.exs"},
          {"\\\\srv\\share\\t", "a\\b", "\\\\srv\\share\\t\\a\\b"},
          {"C:\\", "..\\a", "C:\\a"}
        ],
        do: assert(win32.(root, relative) == joined)

    assert Playwright.Test.MergeReports.resolve_path("/").("/ci/test", "foo/../a_test.exs") == "/ci/test/a_test.exs"
    assert Playwright.Test.MergeReports.resolve_path(nil).("/ci/test", "a_test.exs") == "/ci/test/a_test.exs"
  end

  test "a step's params are reported as JSON has them, their strings text" do
    assert Playwright.Test.TestInfo.to_reported_params(n: 1, s: "a" <> <<255>>) == %{"n" => 1, "s" => "a\uFFFD"}
    assert Playwright.Test.TestInfo.to_reported_params(%{pid: self()}) == nil
    assert Playwright.Test.TestInfo.to_reported_params(nil) == nil
  end

  # Elixir only: blob text is a JS string: a step title that isn't UTF-8 (`Test.step(<<255>>, ...)`)
  # is written with U+FFFD, so the blob is written.
  test "a step title that isn't UTF-8 is written with replacements", %{tmp_dir: tmp_dir} do
    alias Playwright.Test.BlobFormatter
    zip = Path.join(tmp_dir, "report.zip")
    {:ok, this} = BlobFormatter.init(blob_formatter_table: :"#{__MODULE__}.#{System.unique_integer([:positive])}")
    this = %{this | _options: %{outputFile: zip}}

    test = %ExUnit.Test{
      name: :"test steps",
      module: __MODULE__,
      state: nil,
      time: 1000,
      tags: %{file: __ENV__.file, line: 1}
    }

    step = %{
      title: "got " <> <<255>>,
      subtitle: nil,
      category: "test.step",
      params: nil,
      startWallTime: 0,
      duration: 1,
      error: nil,
      location: nil,
      attachments: [],
      annotations: [],
      steps: []
    }

    :ets.insert(
      this.table,
      {{__MODULE__, :"test steps", %{}},
       %{
         status: :passed,
         failures: [],
         stdout: [],
         retry: 0,
         start_time: 0,
         timeout: 60_000,
         attachments: [],
         steps: [step]
       }}
    )

    {:noreply, this} = BlobFormatter.handle_cast({:test_finished, test}, this)
    {:noreply, _this} = BlobFormatter.handle_cast({:suite_finished, %{run: 1000, async: 0, load: nil}}, this)

    assert Enum.any?(
             blob_events(zip),
             &match?(%{"method" => "onStepBegin", "params" => %{"step" => %{"title" => "got \uFFFD"}}}, &1)
           )
  end

  test "an empty report name fails, as upstream's", %{tmp_dir: tmp_dir} do
    this = %{_options: %{fileName: "", outputDir: Path.join(tmp_dir, "blob-report")}, _config: %{}}

    assert_raise RuntimeError, ~r/no file name/, fn -> Playwright.Test.BlobFormatter._prepare_output_file(this) end
    assert File.dir?(tmp_dir)
  end

  test "two partitions' blobs merge into one HTML and JSON report", %{page: page, tmp_dir: tmp_dir} do
    blobs = for partition <- [1, 2], do: run_partition(tmp_dir, partition)
    assert [["report-1.zip"], ["report-2.zip"]] = Enum.map(blobs, &File.ls!/1)

    # Upstream's blob format: its metadata and events in `report.jsonl`, the attachments in
    # `resources/`.
    {:ok, entries} = :zip.unzip(String.to_charlist(Path.join(hd(blobs), "report-1.zip")), [:memory])
    entries = Map.new(entries, fn {name, content} -> {to_string(name), content} end)
    events = entries |> Map.fetch!("report.jsonl") |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)

    assert %{"method" => "onBlobReportMetadata", "params" => %{"version" => 2, "shard" => %{"current" => 1}}} =
             hd(events)

    assert ["onConfigure", "onProject", "onBegin"] = events |> tl() |> Enum.take(3) |> Enum.map(& &1["method"])
    assert %{"method" => "onEnd"} = List.last(events)
    methods = Enum.map(events, & &1["method"])
    for method <- ~w(onTestBegin onStepBegin onStepEnd onAttach onTestEnd onError), do: assert(method in methods)
    # A step's `params` (`toReportedParams`).
    assert Enum.any?(
             events,
             &match?(
               %{"method" => "onStepBegin", "params" => %{"step" => %{"title" => "inner", "params" => %{"n" => 1}}}},
               &1
             )
           )

    assert Enum.any?(Map.keys(entries), &String.starts_with?(&1, "resources/"))

    # Merged, as `mix playwright.merge_reports all --reporter html,json` does.
    all = Path.join(tmp_dir, "all-blob-reports")
    File.mkdir_p!(all)
    for blob <- blobs, file <- File.ls!(blob), do: File.cp!(Path.join(blob, file), Path.join(all, file))
    html = Path.join(tmp_dir, "playwright-report")
    json = Path.join(tmp_dir, "report.json")

    output =
      elixir(
        [
          "-pa",
          ebin(),
          "-e",
          ~s|:ok = Application.load(:playwright); Playwright.Test.MergeReports.create_merged_report(#{inspect(all)}, ["html", "json"])|
        ],
        %{
          "PLAYWRIGHT_HTML_OUTPUT_DIR" => html,
          "PLAYWRIGHT_HTML_OPEN" => "never",
          "PLAYWRIGHT_JSON_OUTPUT_FILE" => json
        }
      )

    assert output =~ "merging reports from #{all}"
    assert output =~ "finished building report"

    # One JSON report of both partitions.
    report = JSON.decode!(File.read!(json))
    # The merged run's config: both partitions' workers (8 each), their test directory.
    assert %{"workers" => 16, "rootDir" => root_dir, "projects" => [%{"testDir" => root_dir}]} = report["config"]
    assert root_dir == Path.join(File.cwd!(), "test")
    assert %{"expected" => 5, "unexpected" => 1, "skipped" => 2, "flaky" => 0} = report["stats"]
    assert [%{"message" => setup_all_error}] = report["errors"]
    assert setup_all_error =~ "setup_all on purpose"
    [%{"specs" => specs, "suites" => [%{"title" => "checkout", "specs" => [failing]}]}] = report["suites"]

    assert Enum.sort(Enum.map(specs, & &1["title"])) ==
             Enum.sort([
               "annotated and prints",
               "fails as expected",
               "untraced",
               "passes",
               "passes",
               "skips",
               "does not run"
             ])

    assert %{
             "tests" => [
               %{
                 "status" => "unexpected",
                 "results" => [%{"status" => "failed", "errors" => [%{"message" => message}]}]
               }
             ]
           } =
             failing

    assert message =~ "on purpose"
    annotated = Enum.find(specs, &(&1["title"] == "annotated and prints"))
    assert [%{"annotations" => [%{"type" => "issue"}], "results" => [result]}] = annotated["tests"]
    assert result["stdout"] == [%{"text" => "hello from stdout\n"}]

    # One HTML report: both partitions' tests, a failure's trace in the trace viewer.
    url = Playwright.Test.ReportServer.serve_folder(html, "localhost", nil)
    Page.goto!(page, url)
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "Failed1"))

    for title <- ["checkout › fails", "annotated and prints", "fails as expected"],
        do: Expect.to_be_visible!(Page.get_by_role(page, :link, name: title))

    Locator.click!(Page.get_by_role(page, :link, name: "checkout › fails"))
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "screenshot", exact: true))
    trace_url = page |> Page.get_by_role(:link, name: "View Trace") |> Locator.first() |> Locator.get_attribute!("href")
    Page.goto!(page, trace_url)
    Expect.to_be_visible!(Page.get_by_text(page, "Set content", exact: false) |> Locator.first(), timeout: 15_000)

    # A JSON report on stdout, without an output file: no status lines around it.
    stdout_dir = Path.join(tmp_dir, "stdout-merge")
    File.mkdir_p!(stdout_dir)
    for blob <- blobs, file <- File.ls!(blob), do: File.cp!(Path.join(blob, file), Path.join(stdout_dir, file))

    stdout =
      elixir(
        [
          "-pa",
          ebin(),
          "-e",
          ~s|:ok = Application.load(:playwright); Playwright.Test.MergeReports.create_merged_report(#{inspect(stdout_dir)}, ["json"])|
        ],
        %{}
      )

    assert %{"stats" => %{"unexpected" => 1}} = JSON.decode!(stdout)
  end
end
