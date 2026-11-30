defmodule Playwright.Test.HTMLFormatterTest do
  # `Playwright.Test.HTMLFormatter`: a suite in a child BEAM (`test/support/test_runner_impl.exs`,
  # mode `html`) writes the report, which the driver's report app renders here, in a browser,
  # served as `mix playwright.show_report` serves it: the runtime check of the report's JSON.
  use Playwright.Case, async: true

  alias Playwright.RemoteServer.ChildProcess

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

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

  test "the driver's report app renders the report: tests, a failure's error, steps, attachments, its trace",
       %{page: page, tmp_dir: tmp_dir} do
    report = write_report(tmp_dir)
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

  # The status of `GET <target>` on the loopback server of `port`, its Host header `localhost`.
  defp raw_status(port, target) do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 5000)
    :ok = :gen_tcp.send(socket, "GET #{target} HTTP/1.1\r\nHost: localhost:#{port}\r\nConnection: close\r\n\r\n")
    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  # The status of a `GET` of `url` (its path, `/` by default) with the Host header `host`.
  defp status(url, host) do
    %URI{host: address, port: port, path: path} = URI.parse(url)
    {:ok, address} = :inet.parse_address(String.to_charlist(String.trim(address, "[") |> String.trim("]")))
    {:ok, socket} = :gen_tcp.connect(address, port, [:binary, active: false], 5000)
    :ok = :gen_tcp.send(socket, "GET #{path || "/"} HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  # Upstream's `computeAllowedHosts` and `isAllowedHost` (httpServer.ts): a loopback server
  # answers a foreign Host header (DNS rebinding) with 403; one bound to a public address any.
  # IPv6 too (`::1`), its URL in brackets.
  test "the report server checks the Host header of a loopback bind, also on IPv6", %{tmp_dir: tmp_dir} do
    File.write!(Path.join(tmp_dir, "index.html"), "report")

    for {host, address} <- [{"localhost", "127.0.0.1"}, {"::1", "[::1]"}, {"0.0.0.0", "127.0.0.1"}] do
      url = Playwright.Test.ReportServer.serve_folder(tmp_dir, host, nil)
      %URI{port: port} = URI.parse(url)
      assert url == "http://#{if host == "::1", do: "[::1]", else: host}:#{port}/"
      local = "http://#{address}:#{port}/"
      assert status(local, "localhost:#{port}") == 200
      assert status(local, "[::1]:#{port}") == 200
      assert status(local, "evil.example:#{port}") == if(host == "0.0.0.0", do: 200, else: 403)
    end

    # `serveFile`'s `isRealPathInside`: a file through a symlink out of the report is 403, one in
    # it served, for each form of the request target (the `:httpd` server's own answer otherwise:
    # 404 for a name that doesn't exist, 400 for a backslash, 301 for a folder without its `/`).
    report = escape_report(tmp_dir)
    File.ln_s!(Path.join(report, "inside"), Path.join(report, "alias"))
    url = Playwright.Test.ReportServer.serve_folder(report, "localhost", nil)
    %URI{port: port} = URI.parse(url)
    long = "/D/" <> String.duplicate("a", 5000)

    for {target, escape, inside} <- [
          {"/D/x", 403, 200},
          {"//D/x", 403, 200},
          {"/./D/x", 403, 200},
          {"/inside/../D/x", 403, 200},
          {"/%2e%2e/report/D/x", 404, 404},
          {"/D%2fx", 404, 404},
          {"/D%5cx", 404, 404},
          {"/D\\x", 400, 400},
          {"/D/x?y=1", 403, 200},
          {"/D/x#y", 403, 200},
          {"http://localhost:#{port}/D/x", 403, 200},
          {"/D/sub/", 403, 200},
          {"/D/sub", 403, 301},
          {"/D/x%00", 403, 404},
          {long, 403, 404}
        ] do
      assert raw_status(port, String.replace(target, "D", "escape")) == escape, target
      assert raw_status(port, String.replace(target, "D", "inside")) == inside, target
    end

    assert raw_status(port, "/alias/x") == 200
    assert raw_status(port, "/") == 200

    # The Host header's hostname as upstream's `hostnameFromHostHeader` takes it (the expected
    # answers are upstream's for these headers, computed in Node).
    allowed = ["localhost", "127.0.0.1", "[::1]"]

    for {header, ok?} <- [
          {"localhost:9323", true},
          {"LOCALHOST:9323", true},
          {"localhost.", false},
          {"localhost.:9323", false},
          {"[::1]:9323", true},
          {"[::1]", true},
          {"[::1", false},
          {"user@localhost", false},
          {"localhost:1:2", true},
          {"127.0.0.1.", false},
          {"evil.example", false}
        ],
        do: assert(Playwright.Test.ReportServer.allowed_host?(header, allowed) == ok?, header)

    assert Playwright.Test.ReportServer.compute_allowed_hosts("example.com", "93.184.216.34") == nil

    assert Playwright.Test.ReportServer.compute_allowed_hosts("localhost", "0.0.0.0") == [
             "localhost",
             "127.0.0.1",
             "[::1]"
           ]
  end

  # A report with `escape` linked out of it, `inside` a folder of it: each holds `x` and
  # `sub/index.html`.
  defp escape_report(tmp_dir) do
    root = Path.join(tmp_dir, "report")
    outside = Path.join(tmp_dir, "outside")

    for dir <- [Path.join(root, "inside"), outside] do
      File.mkdir_p!(Path.join(dir, "sub"))
      File.write!(Path.join(dir, "x"), "x")
      File.write!(Path.join(dir, "sub/index.html"), "sub")
    end

    File.write!(Path.join(root, "index.html"), "report")
    File.ln_s!(outside, Path.join(root, "escape"))
    root
  end

  require Record
  Record.defrecordp(:mod, Record.extract(:mod, from_lib: "inets/include/httpd.hrl"))

  # The guard checks the file `:mod_alias` resolved, the one `:mod_get` serves, for request targets
  # as an OTP without `httpd_request`'s slash collapse passes them on (28.0, 27.0): `//escape/x`
  # is `report//escape/x`, not the authority `escape`.
  test "the server's guard checks the file :mod_alias resolves, whatever the request target", %{tmp_dir: tmp_dir} do
    root = escape_report(tmp_dir)
    config = :ets.new(:config, [:set, :public])
    :ets.insert(config, [{:document_root, String.to_charlist(root)}, {:directory_index, [~c"index.html"]}])
    :ets.insert(config, {:playwright_allowed_hosts, ["localhost"]})

    guard = fn target ->
      info = mod(config_db: config, request_uri: String.to_charlist(target), data: [], method: ~c"GET")
      info = mod(info, parsed_header: [{~c"host", ~c"localhost:1"}])
      {:proceed, data} = :mod_alias.do(info)

      case Playwright.Test.ReportServer.HostCheck.do(mod(info, data: data)) do
        {:proceed, _data} -> :served
        {:break, [{:response, {403, _}}]} -> :forbidden
      end
    end

    for target <- ["/D/x", "//D/x", "/./D/x", "/D/x?y=1", "/D/sub/", "/D//sub/"] do
      assert guard.(String.replace(target, "D", "escape")) == :forbidden, target
      assert guard.(String.replace(target, "D", "inside")) == :served, target
    end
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

    # An entry out of the temporary folder (`extractZip`'s checks): the extraction fails.
    evil = Path.join(tmp_dir, "evil.zip")
    {:ok, _} = :zip.create(String.to_charlist(evil), [{~c"index.html", "<html></html>"}, {~c"a/../../evil.txt", "x"}])

    assert_raise RuntimeError, ~r/Failed to extract report from .*invalid relative path: a\/..\/..\/evil.txt/, fn ->
      Playwright.Test.HTMLFormatter.resolve_report_folder(evil)
    end

    assert_raise RuntimeError, ~s(No report found at "#{tmp_dir}/missing"), fn ->
      Playwright.Test.HTMLFormatter.resolve_report_folder(Path.join(tmp_dir, "missing"))
    end
  end

  test "the report's JSON has the keys of upstream's types.d.ts", %{tmp_dir: tmp_dir} do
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
  end
end
