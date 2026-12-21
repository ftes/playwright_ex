defmodule Playwright.Test.HTMLFormatterTest do
  # `Playwright.Test.HTMLFormatter`: a suite in a child BEAM (`test/support/test_runner_impl.exs`,
  # mode `html`) writes the report, which the driver's report app renders here, in a browser,
  # served as `mix playwright.show_report` serves it: the runtime check of the report's JSON.
  use Playwright.Case, async: true

  alias Playwright.RemoteServer.ChildProcess

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  test "repeated steps with attachments stay separate" do
    step = %{
      title: "upload",
      category: "test.step",
      subtitle: nil,
      location: %{file: "upload.exs"},
      error: nil,
      steps: [],
      duration: 1,
      attachments: [0]
    }

    other = %{step | attachments: [1]}
    assert [%{step: ^step}, %{step: ^other}] = Playwright.Test.HTMLFormatter.dedupe_steps([step, other])
  end

  defp write_report(tmp_dir) do
    ebin = Path.dirname(:code.which(Playwright))
    script = Path.join([__DIR__, "..", "..", "support", "test_runner_impl.exs"])
    browser = System.get_env("BROWSER", "chromium")
    args = ["-pa", ebin, script, "html", Path.join(tmp_dir, "test-results"), browser]
    child = ChildProcess.start(System.find_executable("elixir"), args, %{"PWTEST_UNDER_TEST" => nil})
    on_exit(fn -> ChildProcess.stop(child) end)
    assert ChildProcess.exit_code(child, 60_000) == 0
    Path.join(tmp_dir, "playwright-report")
  end

  # One run of the child suite: the report's JSON against upstream's `types.d.ts`, then rendered.
  test "the report has the keys of upstream's types.d.ts, and the driver's report app renders it",
       %{page: page, tmp_dir: tmp_dir} do
    report = write_report(tmp_dir)
    html = File.read!(Path.join(report, "index.html"))

    [_, base64] =
      Regex.run(~r/<template id="playwrightReportBase64">data:application\/zip;base64,([^<]*)<\/template>/, html)

    {:ok, files} = :zip.unzip(Base.decode64!(base64), [:memory])
    files = Map.new(files, fn {name, json} -> {to_string(name), JSON.decode!(json)} end)

    types =
      Playwright.HTMLReportTypes.parse(
        Path.join(Playwright.Upstream.ensure!(), "packages/html-reporter/src/types.d.ts")
      )

    report_json = Map.fetch!(files, "report.json")
    Playwright.HTMLReportTypes.assert_shape(types, "HTMLReport", report_json)
    assert map_size(files) == length(report_json["files"]) + 1

    for summary <- report_json["files"] do
      test_file = Map.fetch!(files, summary["fileId"] <> ".json")
      Playwright.HTMLReportTypes.assert_shape(types, "TestFile", test_file)
    end

    tests =
      for {name, file} <- files, name != "report.json", test <- file["tests"], into: %{}, do: {test["title"], test}

    # A call's step without the test's trace, as upstream's (index.ts's `onApiCallBegin`).
    %{"results" => [%{"steps" => steps}]} = tests["untraced"]
    assert Enum.any?(steps, &(&1["title"] == "Set content"))

    assert File.regular?(Path.join(report, "index.html"))
    assert File.regular?(Path.join([report, "trace", "index.html"]))

    url = Playwright.Test.ReportServer.serve_folder(report, "localhost", nil)
    Page.goto!(page, url)

    # The run's stats, its failed `setup_all`, and the tests (a describe's in its path).
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "Failed1"))
    Expect.to_be_visible!(Page.get_by_role(page, :link, name: "Skipped2"))
    Expect.to_be_visible!(Page.get_by_text(page, "setup_all on purpose"))

    for title <- ["checkout › fails", "annotated and prints", "fails as expected"],
        do: Expect.to_be_visible!(Page.get_by_role(page, :link, name: title))

    # A failure: its error, its steps, its attachments.
    Locator.click!(Page.get_by_role(page, :link, name: "checkout › fails"))
    Expect.to_be_visible!(Page.get_by_text(page, ~r"^\s*on purpose$"m) |> Locator.first())

    for step <- ["Set content", "pay"],
        do: Expect.to_be_visible!(Page.get_by_text(page, step, exact: true) |> Locator.first())

    for name <- ["screenshot", "trace", "error-context"],
        do: Expect.to_be_visible!(Page.get_by_role(page, :link, name: name, exact: true))

    # Its trace opens in the trace viewer the report ships.
    trace_url = page |> Page.get_by_role(:link, name: "View Trace") |> Locator.first() |> Locator.get_attribute!("href")
    assert trace_url =~ ~r"/trace/index\.html\?trace=.*/data/[0-9a-f]{40}\.zip$"
    Page.goto!(page, trace_url)
    Expect.to_be_visible!(Page.get_by_text(page, "Set content", exact: false) |> Locator.first(), timeout: 15_000)

    # An annotation and the test's stdout.
    Page.goto!(page, url)
    Locator.click!(Page.get_by_role(page, :link, name: "annotated and prints"))
    Expect.to_be_visible!(Page.get_by_text(page, "https://example.com/1"))
    # The stdout attachment, expanded.
    Locator.click!(Page.get_by_text(page, "stdout", exact: true))
    Expect.to_be_visible!(Page.get_by_text(page, "hello from stdout"))
  end

  test "the report server stops when its caller exits", %{tmp_dir: tmp_dir} do
    parent = self()

    {_pid, ref} =
      spawn_monitor(fn ->
        send(parent, {:url, Playwright.Test.ReportServer.serve_folder(tmp_dir, "localhost", nil)})
      end)

    assert_receive {:url, url}
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    %URI{port: port} = URI.parse(url)

    # Its port closes.
    Playwright.Expect.poll!(
      fn -> match?({:error, _}, :gen_tcp.connect(~c"localhost", port, [], 100)) end,
      &assert(&1)
    )
  end

  # The status of `GET <path>` on the loopback server of `port`, with the Host header `host`.
  defp status(port, path, host) do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 5000)
    :ok = :gen_tcp.send(socket, "GET #{path} HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  # Upstream's `isAllowedHost` of a loopback bind (against DNS rebinding) and `serveFile`'s
  # `isRealPathInside`: a foreign Host header and a symlink out of the report are refused.
  test "the report server refuses a foreign Host and a symlink out of the report", %{tmp_dir: tmp_dir} do
    report = Path.join(tmp_dir, "report")
    outside = Path.join(tmp_dir, "outside")
    File.mkdir_p!(report)
    File.mkdir_p!(outside)
    File.write!(Path.join(report, "index.html"), "report")
    File.write!(Path.join(outside, "secret.txt"), "secret")
    File.ln_s!(outside, Path.join(report, "escape"))
    %URI{port: port} = URI.parse(Playwright.Test.ReportServer.serve_folder(report, "localhost", nil))
    host = "localhost:#{port}"

    assert status(port, "/", host) == 200
    assert status(port, "/", "evil.example:#{port}") == 403
    assert status(port, "/escape/secret.txt", host) == 403
  end

  test "show-report takes a folder or a .zip of one", %{tmp_dir: tmp_dir} do
    folder = Path.join(tmp_dir, "report")
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "index.html"), "<html></html>")
    assert Playwright.Test.HTMLFormatter.resolve_report_folder(folder) == folder

    zip = Path.join(tmp_dir, "report.zip")
    {:ok, _} = :zip.create(String.to_charlist(zip), [~c"index.html"], cwd: String.to_charlist(folder))
    extracted = Playwright.Test.HTMLFormatter.resolve_report_folder(zip)
    assert File.read!(Path.join(extracted, "index.html")) == "<html></html>"

    assert_raise RuntimeError, ~s(No report found at "#{tmp_dir}/missing"), fn ->
      Playwright.Test.HTMLFormatter.resolve_report_folder(Path.join(tmp_dir, "missing"))
    end
  end
end
