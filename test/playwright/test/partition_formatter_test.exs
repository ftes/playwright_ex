defmodule Playwright.Test.PartitionFormatterTest do
  # `Playwright.Test.PartitionFormatter` and `mix playwright.merge_reports`: two partitions of a
  # suite in child BEAMs (`test/support/test_runner_impl.exs`, mode `partition`) each write a zip,
  # which a third child merges into one HTML and one JSON report; the driver's report app renders
  # the merged one here, in a browser.
  use Playwright.Case, async: true

  alias Playwright.RemoteServer.ChildProcess
  alias Playwright.Test.PartitionFormatter

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  # The child's `MIX_TEST_PARTITION` is its own, not this run's (CI runs the suite partitioned).
  defp elixir(args, env) do
    env = Map.merge(%{"PWTEST_UNDER_TEST" => nil, "MIX_TEST_PARTITION" => nil}, env)
    child = ChildProcess.start(System.find_executable("elixir"), args, env)
    on_exit(fn -> ChildProcess.stop(child) end)
    assert ChildProcess.exit_code(child, 60_000) == 0, ChildProcess.output(child)
  end

  defp ebin, do: Path.dirname(:code.which(Playwright))

  test "two partitions merge into one HTML and JSON report", %{page: page, tmp_dir: tmp_dir} do
    script = Path.join([__DIR__, "..", "..", "support", "test_runner_impl.exs"])
    all = Path.join(tmp_dir, "all")
    File.mkdir_p!(all)

    for partition <- ["1", "2"] do
      output_dir = Path.join([tmp_dir, partition, "test-results"])

      # `--partitions 2`, as in `mix test`'s command line, which the formatter reads.
      args = [script, "partition", output_dir, System.get_env("BROWSER", "chromium"), "--partitions", "2"]

      elixir(["-pa", ebin() | args], %{
        "MIX_TEST_PARTITION" => partition
      })

      zip = "report-#{partition}.zip"
      File.cp!(Path.join([tmp_dir, partition, "partition-report", zip]), Path.join(all, zip))
      {:ok, [{_, bin}]} = :zip.unzip(String.to_charlist(Path.join(all, zip)), [:memory, file_list: [~c"report.bin"]])
      assert %{partition: ^partition, partitions: 2} = :erlang.binary_to_term(bin)
    end

    html = Path.join(tmp_dir, "playwright-report")
    json = Path.join(tmp_dir, "report.json")

    merge =
      ~s|:ok = Application.load(:playwright); #{inspect(PartitionFormatter)}.merge!(#{inspect(all)}, ["html", "json"])|

    elixir(["-pa", ebin(), "-e", merge], %{
      "PLAYWRIGHT_HTML_OUTPUT_DIR" => html,
      "PLAYWRIGHT_HTML_OPEN" => "never",
      "PLAYWRIGHT_JSON_OUTPUT_FILE" => json
    })

    # One JSON report of both partitions: a failure with its error, its trace extracted.
    report = JSON.decode!(File.read!(json))
    assert %{"expected" => 3, "unexpected" => 1, "skipped" => 2, "flaky" => 0} = report["stats"]
    assert [%{"message" => setup_all_error}] = report["errors"]
    assert setup_all_error =~ "setup_all on purpose"
    [%{"specs" => specs, "suites" => [%{"title" => "checkout", "specs" => [failing]}]}] = report["suites"]
    assert length(specs) == 5
    # A test of `Playwright.Test.fail/2` that failed: expected, as in an unmerged report.
    assert %{
             "tests" => [
               %{"status" => "expected", "expectedStatus" => "failed", "results" => [%{"status" => "failed"}]}
             ]
           } =
             Enum.find(specs, &(&1["title"] == "fails as expected in one"))

    assert %{"tests" => [%{"status" => "unexpected", "results" => [result]}]} = failing
    assert [%{"message" => message}] = result["errors"]
    assert message =~ "on purpose"
    assert [trace] = for(%{"name" => "trace", "path" => path} <- result["attachments"], do: path)
    assert String.starts_with?(trace, all) and File.regular?(trace)
    # A file of a few MB, zipped from disk, extracted whole.
    [passes] = for %{"title" => "passes in one", "tests" => [%{"results" => [r]}]} <- specs, do: r
    assert [big] = for(%{"name" => "big", "path" => path} <- passes["attachments"], do: path)
    assert String.starts_with?(big, all) and File.stat!(big).size == 3_000_000
    # Its stdout, stored once with its test case, through the merge.
    assert passes["stdout"] == [%{"text" => "from partition one\n"}]

    # One HTML report: both partitions' tests, the failure's trace in the trace viewer.
    url = Playwright.Test.ReportServer.serve_folder(html, "localhost", nil)
    Page.goto!(page, url)
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "Failed1"))
    Expect.to_be_visible!(Page.get_by_text(page, "setup_all on purpose"))

    for title <- ["passes in one", "passes in two", "fails as expected in one", "checkout › fails in one"],
        do: Expect.to_be_visible!(Page.get_by_role(page, :link, name: title))

    Locator.click!(Page.get_by_role(page, :link, name: "checkout › fails in one"))
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "screenshot", exact: true))
    trace_url = page |> Page.get_by_role(:link, name: "View Trace") |> Locator.first() |> Locator.get_attribute!("href")
    Page.goto!(page, trace_url)
    Expect.to_be_visible!(Page.get_by_text(page, "Set content", exact: false) |> Locator.first(), timeout: 15_000)
  end

  defp write_zip(dir, name, data) do
    File.mkdir_p!(dir)

    data =
      Map.merge(
        %{
          version: 2,
          test_cases: [],
          attachments: [],
          partition: "",
          partitions: nil,
          start_time: 0,
          duration: 0,
          errors: [],
          opts: []
        },
        data
      )

    {:ok, _} = :zip.create(String.to_charlist(Path.join(dir, name)), [{~c"report.bin", :erlang.term_to_binary(data)}])
  end

  test "a report of another format version is refused", %{tmp_dir: tmp_dir} do
    write_zip(tmp_dir, "report-1.zip", %{version: 0})

    assert_raise RuntimeError, ~r"report-1\.zip is a partition report of format version 0, .* reads version 2", fn ->
      PartitionFormatter.merge!(tmp_dir, ["json"])
    end
  end

  test "the HTML report's output folder must not hold the reports to merge" do
    for dir <- ["playwright-report", "playwright-report/partitions"] do
      assert_raise RuntimeError, ~r"holds the partition reports of #{dir} and is removed", fn ->
        PartitionFormatter.check_html_folder!(Path.expand("playwright-report"), dir)
      end
    end

    assert PartitionFormatter.check_html_folder!(Path.expand("playwright-report"), "partition-report") == nil
    assert PartitionFormatter.check_html_folder!(Path.expand("playwright-report/html"), "playwright-report") == nil
  end

  # A leftover report of an earlier run: it repeats a test, without `--partitions` in the command
  # line (an alias), or with it a partition or another count. The task's error has no stacktrace.
  test "reports of different runs are refused, a missing partition warned about", %{tmp_dir: tmp_dir} do
    test_case = %{id: "a-b", title: "passes", file: "a_test.exs"}

    for {reports, message} <- [
          {[{"1", nil, [test_case]}, {"2", nil, [test_case]}], ~s(both ran a_test.exs: "passes")},
          {[{"1", 2, []}, {"2", 2, []}, {"3", 4, []}], "of 2 and 4 partitions"},
          {[{"1", 2, []}, {"2", 2, []}, {"2", 2, []}], "both partition 2"}
        ] do
      dir = Path.join(tmp_dir, "#{System.unique_integer([:positive])}")

      for {{partition, partitions, test_cases}, index} <- Enum.with_index(reports, 1) do
        data = %{partition: partition, partitions: partitions, test_cases: test_cases}
        write_zip(dir, "report-#{index}.zip", data)
      end

      error = assert_raise Mix.Error, fn -> Mix.Tasks.Playwright.MergeReports.run([dir, "--reporter", "json"]) end
      assert error.message =~ ~r"^report-\d\.zip and report-\d\.zip are reports of different runs"
      assert error.message =~ message
      assert error.message =~ "delete the folder's old reports"
    end

    write_zip(tmp_dir, "report-1.zip", %{partition: "1", partitions: 3})
    write_zip(tmp_dir, "report-3.zip", %{partition: "3", partitions: 3})

    # A partition without test files has no report: a warning, the merge goes on.
    assert ExUnit.CaptureIO.capture_io(:stderr, fn -> assert PartitionFormatter.merge!(tmp_dir, []) == :ok end) ==
             "No report of partition 2 of 3: merged without it. A partition with no test files writes none.\n"
  end
end
