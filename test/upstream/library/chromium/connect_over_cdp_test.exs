# Copyright 2018 Google Inc. All rights reserved.
# Modifications copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Library.Chromium.ConnectOverCdpTest do
  @upstream "tests/library/chromium/connect-over-cdp.spec.ts"
  use Playwright.UpstreamCase, async: true

  alias Playwright.APIRequest
  alias Playwright.APIRequestContext
  alias Playwright.APIResponse
  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.BrowserType
  alias Playwright.CDPSession
  alias Playwright.Download
  alias Playwright.Expect
  alias Playwright.Locator
  alias Playwright.Page
  alias Playwright.Promise
  alias Playwright.RemoteServer.LaunchServer
  alias Playwright.Runtime
  alias Playwright.TestProxy
  alias Playwright.TestServer
  alias Playwright.Tracing
  alias Playwright.Worker

  # Deviations:
  #   * `connectOverCDP({ endpointURL })` is `connect_over_cdp(browser_type, endpoint_url, options)`:
  #     the API docs have the endpoint as the first argument only.
  #   * `9339 + testInfo.workerIndex` is a free port (modules run in parallel).
  #   * `http.get(.../json/version/)` uses the API request context.

  if @browser_name != "chromium", do: @moduletag(skip: "upstream skip: chromium only")

  setup {TestProxy, :proxy_server}

  defp header(conn, name), do: List.first(Plug.Conn.get_req_header(conn, name))

  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  defp launch_with_port(browser_type, args \\ []) do
    port = free_port()
    browser_server = BrowserType.launch!(browser_type, args: ["--remote-debugging-port=#{port}" | args])
    on_exit(fn -> Browser.close(browser_server) end)
    {browser_server, port}
  end

  # A driver of its own, started with `env` (upstream sets `process.env` in its in-process server).
  defp browser_type_with_env(name, env) do
    Playwright.chromium(start_playwright(name, env))
  end

  defp json_version(playwright, port) do
    request = APIRequest.new_context!(Playwright.request(playwright))
    json = request |> APIRequestContext.get!("http://127.0.0.1:#{port}/json/version/") |> APIResponse.text!()
    APIRequestContext.dispose!(request)
    json
  end

  # issue: https://github.com/microsoft/playwright/issues/43880
  @tag :tmp_dir
  test "CD-001 should connect to an existing cdp session", %{
    browser_type: browser_type,
    create_user_data_dir: create_user_data_dir,
    tmp_dir: tmp_dir
  } do
    config_home = create_user_data_dir.()
    user_data_dir = Path.join(config_home, "google-chrome")

    browser_server =
      BrowserType.launch_persistent_context!(browser_type, user_data_dir, args: ["--remote-debugging-port=0"])

    try do
      active_port =
        Expect.to_pass!(fn ->
          value = File.read!(Path.join(user_data_dir, "DevToolsActivePort"))
          assert value =~ ~r|^\d+\n/devtools/browser/.+|
          value
        end)

      [port | _] = String.split(active_port, "\n")
      cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
      contexts = Browser.contexts(cdp_browser)
      assert length(contexts) == 1
      Browser.close!(cdp_browser)

      if match?({:unix, :linux}, :os.type()) do
        # deviation: the other client is a driver of its own started with `env`, whose contexts are
        # asserted directly (upstream: a Node.js child process running the JS client, its stdout).
        for {env, i} <-
              Enum.with_index([
                %{"CHROME_USER_DATA_DIR" => "", "CHROME_CONFIG_HOME" => "", "XDG_CONFIG_HOME" => config_home},
                %{
                  "CHROME_USER_DATA_DIR" => "",
                  "CHROME_CONFIG_HOME" => config_home,
                  "XDG_CONFIG_HOME" => Path.join(tmp_dir, "unused-config")
                },
                %{
                  "CHROME_USER_DATA_DIR" => user_data_dir,
                  "CHROME_CONFIG_HOME" => Path.join(tmp_dir, "unused-config"),
                  "XDG_CONFIG_HOME" => Path.join(tmp_dir, "unused-xdg-config")
                }
              ]) do
          child_browser_type = browser_type_with_env(:"connect_over_cdp_channel_#{i}", Map.to_list(env))
          browser = BrowserType.connect_over_cdp!(child_browser_type, "chrome")
          contexts = Browser.contexts(browser)
          Browser.close!(browser)
          assert length(contexts) == 1
        end
      end
    after
      BrowserContext.close!(browser_server)
    end
  end

  test "CD-002 should connect when an existing page has no renderer", %{browser_type: browser_type, server: server} do
    {browser_server, port} = launch_with_port(browser_type)
    # Prepare a page without a renderer, e.g. one discarded by the Memory Saver.
    cdp_browser1 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    context1 = hd(Browser.contexts(cdp_browser1))
    healthy_page1 = BrowserContext.new_page!(context1)
    Page.goto!(healthy_page1, server.prefix <> "/title.html")
    crashed_page1 = BrowserContext.new_page!(context1)
    Page.goto!(crashed_page1, server.empty_page)
    crash = Page.wait_for_event(crashed_page1, :crash)
    Runtime.Promise.void(fn -> Page.goto(crashed_page1, "chrome://crash") end)
    Promise.await!(crash)
    Browser.close!(cdp_browser1)

    # Connecting again should not hang on the page without a renderer,
    # and should not report it at all.
    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    pages = BrowserContext.pages(hd(Browser.contexts(cdp_browser2)))
    assert Enum.map(pages, &Page.url/1) == [server.prefix <> "/title.html"]
    assert Page.title!(hd(pages)) == "Woof-Woof"
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  test "CD-003 should connect when the opener of an existing page has no renderer", %{
    browser_type: browser_type,
    server: server
  } do
    # The popup should be in a different process to survive the crash of the opener.
    {browser_server, port} = launch_with_port(browser_type, ["--site-per-process"])
    cdp_browser1 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    crashed_page1 = BrowserContext.new_page!(hd(Browser.contexts(cdp_browser1)))
    Page.goto!(crashed_page1, server.empty_page)
    popup = Page.wait_for_event(crashed_page1, :popup)
    Page.evaluate!(crashed_page1, "url => { window.open(url); }", server.cross_process_prefix <> "/title.html")
    popup1 = Promise.await!(popup)
    Page.wait_for_load_state!(popup1)
    crash = Page.wait_for_event(crashed_page1, :crash)
    Runtime.Promise.void(fn -> Page.goto(crashed_page1, "chrome://crash") end)
    Promise.await!(crash)
    Browser.close!(cdp_browser1)

    # Connecting again should not report the opener, and should not wait for it.
    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    pages = BrowserContext.pages(hd(Browser.contexts(cdp_browser2)))
    assert Enum.map(pages, &Page.url/1) == [server.cross_process_prefix <> "/title.html"]
    assert Page.title!(hd(pages)) == "Woof-Woof"
    assert Page.opener!(hd(pages)) == nil
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  # On macOS headed Chrome shows each page in its own window: the victim stays "visible", so
  # chrome://discards disables [Urgent Discard] and the click times out.
  # A test-level `skip: nil` would override the module's chromium-only skip.
  @tag skip:
         (cond do
            @browser_name != "chromium" ->
              "upstream skip: chromium only"

            match?({:unix, :darwin}, :os.type()) ->
              "env: headed Chrome on macOS: the page is visible and can't be discarded"

            true ->
              nil
          end)
  # annotation: { type: 'issue', description: 'https://github.com/microsoft/playwright/issues/41714' }
  @tag :headed
  test "CD-004 should connect when an existing page has been discarded", %{
    browser_type: browser_type,
    create_user_data_dir: create_user_data_dir,
    server: server
  } do
    port = free_port()
    user_data_dir = create_user_data_dir.()
    # chrome://discards is an internal debug page that is only available with this pref.
    File.write!(Path.join(user_data_dir, "Local State"), JSON.encode!(%{internal_only_uis_enabled: true}))

    context =
      BrowserType.launch_persistent_context!(browser_type, user_data_dir,
        headless: false,
        # Emulating the viewport of a discarded tab crashes the browser in
        # WebContentsImpl::SetDeviceEmulationSize, because it has no view.
        viewport: :null,
        args: [
          "--remote-debugging-port=#{port}",
          # Chrome refuses to discard tabs with DevTools attached, and we attach to all of them.
          "--enable-features=AllowDevtoolsConnectedDiscard"
        ]
      )

    try do
      victim_url = server.prefix <> "/title.html"
      victim = BrowserContext.new_page!(context)
      Page.goto!(victim, victim_url)
      discards = BrowserContext.new_page!(context)
      Page.goto!(discards, "chrome://discards/")
      # Discarding replaces the tab's WebContents, but the url in the table survives.
      row = Page.get_by_role(discards, :row, name: victim_url)
      row |> Locator.get_by_text("Urgent Discard") |> Locator.click!()
      Expect.to_contain_text!(row, "discarded")
      # The renderer process is shut down asynchronously after the discard.
      Page.wait_for_timeout!(discards, 3000)
      # testInfo.attach('discards rows', ...)  -- not ported: test attachments
      # fetch(`http://127.0.0.1:${port}/json/list`); testInfo.attach('targets', ...)  -- not ported: test attachments

      # Connecting should not hang on the discarded page, and the page should not be reported.
      cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
      pages = BrowserContext.pages(hd(Browser.contexts(cdp_browser)))
      assert Enum.sort(Enum.map(pages, &Page.url/1)) == Enum.sort(["about:blank", Page.url(discards)])
      Browser.close!(cdp_browser)
    after
      BrowserContext.close!(context)
    end
  end

  test "CD-005 should cleanup artifacts dir after connectOverCDP disconnects due to ws close"

  # issue: https://github.com/microsoft/playwright/issues/43200
  # test.skip(mode !== 'default', 'launchServer is only available in-process')  -- always default mode
  test "CD-006 should reject pending CDPSession calls when the browser is killed", %{
    browser_type: browser_type,
    launch_server: launch_server
  } do
    port = free_port()
    {:ok, browser_server} = launch_server.(%{args: ["--remote-debugging-port=#{port}"]})
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    context = hd(Browser.contexts(cdp_browser))
    page = BrowserContext.new_page!(context)
    session = BrowserContext.new_cdp_session!(context, page)

    send_promise =
      Runtime.Promise.async(fn ->
        CDPSession.send(session, "Runtime.evaluate", %{expression: "new Promise(() => {})", awaitPromise: true})
      end)

    LaunchServer.kill(browser_server)
    {:error, error} = Runtime.Promise.await(send_promise)
    assert error.message =~ "Target page, context or browser has been closed"
  end

  @tag :tmp_dir
  test "CD-007 should write traces to provided artifactsDir on connectOverCDP", %{
    browser_type: browser_type,
    tmp_dir: tmp_dir
  } do
    # test.skip(trace === 'on');  -- tracing is off
    {browser_server, port} = launch_with_port(browser_type)
    artifacts_dir = Path.join(tmp_dir, "custom-artifacts")

    cdp_browser =
      BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/", artifacts_dir: artifacts_dir)

    # expect(toImpl(cdpBrowser).options.artifactsDir).toBe(artifactsDir);  -- not ported: toImpl (server internals)
    # expect(toImpl(cdpBrowser).options.tracesDir).toBe(artifactsDir);  -- not ported: toImpl (server internals)

    context = hd(Browser.contexts(cdp_browser))
    Tracing.start!(BrowserContext.tracing(context), name: "cdp-trace", snapshots: true, screenshots: true)
    page = BrowserContext.new_page!(context)
    Page.set_content!(page, "<button>Hello</button>")
    Expect.poll!(fn -> File.exists?(Path.join(artifacts_dir, "cdp-trace.trace")) end, &assert(&1 == true))
    Tracing.stop_chunk!(BrowserContext.tracing(context))

    assert File.exists?(Path.join(artifacts_dir, "cdp-trace.network"))
    assert File.exists?(Path.join(artifacts_dir, "resources"))

    test = self()
    Browser.on(cdp_browser, :disconnected, fn _ -> send(test, :disconnected) end)
    Browser.close!(browser_server)
    assert_receive :disconnected

    assert File.exists?(artifacts_dir)
  end

  @tag :tmp_dir
  test "CD-008 should connectOverCDP and manage downloads in default context", %{
    browser_type: browser_type,
    server: server,
    tmp_dir: tmp_dir
  } do
    TestServer.set_route(server, "/downloadWithFilename", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/octet-stream")
      |> Plug.Conn.put_resp_header("content-disposition", "attachment; filename=file.txt")
      |> Plug.Conn.send_resp(200, "Hello world")
    end)

    {_browser_server, port} = launch_with_port(browser_type)
    browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    page = BrowserContext.new_page!(hd(Browser.contexts(browser)))
    Page.set_content!(page, ~s(<a href="#{server.prefix}/downloadWithFilename">download</a>))

    download = Page.wait_for_event(page, :download)
    Page.click!(page, "a")
    download = Promise.await!(download)
    assert Download.page(download) == page
    assert Download.url(download) == "#{server.prefix}/downloadWithFilename"
    assert Download.suggested_filename(download) == "file.txt"

    user_path = Path.join(tmp_dir, "download.txt")
    Download.save_as!(download, user_path)
    assert File.exists?(user_path)
    assert File.read!(user_path) == "Hello world"
  end

  test "CD-009 should connect to an existing cdp session twice", %{browser_type: browser_type, server: server} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser1 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    contexts1 = Browser.contexts(cdp_browser1)
    assert length(contexts1) == 1
    [context1] = contexts1
    page1 = BrowserContext.new_page!(context1)
    Page.goto!(page1, server.empty_page)

    contexts2 = Browser.contexts(cdp_browser2)
    assert length(contexts2) == 1
    [context2] = contexts2
    page2 = BrowserContext.new_page!(context2)
    Page.goto!(page2, server.empty_page)

    assert length(BrowserContext.pages(context1)) == 2
    assert length(BrowserContext.pages(context2)) == 2

    Page.evaluate!(page1, "() => alert('dialog race')")
    assert Page.title!(hd(BrowserContext.pages(context2))) == ""

    Browser.close!(cdp_browser1)
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  test "CD-010 should connect to existing page with iframe and navigate", %{browser_type: browser_type, server: server} do
    {browser_server, port} = launch_with_port(browser_type)
    context1 = Browser.new_context!(browser_server)
    page = BrowserContext.new_page!(context1)
    Page.goto!(page, server.prefix <> "/frames/one-frame.html")
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    Page.goto!(hd(BrowserContext.pages(hd(contexts))), server.empty_page)
    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-011 should connect to existing service workers", %{browser_type: browser_type, server: server} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser1 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}")
    context = hd(Browser.contexts(cdp_browser1))
    page = BrowserContext.new_page!(hd(Browser.contexts(cdp_browser1)))
    worker = BrowserContext.wait_for_event(context, :service_worker)
    Page.goto!(page, server.prefix <> "/serviceworkers/empty/sw.html")
    worker = Promise.await!(worker)
    assert Worker.evaluate!(worker, "() => self.toString()") == "[object ServiceWorkerGlobalScope]"
    Browser.close!(cdp_browser1)

    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}")
    context2 = hd(Browser.contexts(cdp_browser2))
    assert length(BrowserContext.service_workers(context2)) == 1
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  test "CD-012 should connect over a ws endpoint", %{browser_type: browser_type, playwright: playwright} do
    {browser_server, port} = launch_with_port(browser_type)
    json = json_version(playwright, port)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, JSON.decode!(json)["webSocketDebuggerUrl"])
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    Browser.close!(cdp_browser)

    # also connect with the deprecated wsEndpoint option
    # (the API has no `wsEndpoint` option: the endpoint is the first argument)
    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, JSON.decode!(json)["webSocketDebuggerUrl"])
    contexts2 = Browser.contexts(cdp_browser2)
    assert length(contexts2) == 1
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  test "CD-013 should send extra headers with connect request", %{browser_type: browser_type, server: server} do
    # `server.waitForWebSocketConnectionRequest()`: the upgrade request (TestServer has no WebSocket).
    request = TestServer.wait_for_web_socket_connection_request(server)

    BrowserType.connect_over_cdp(browser_type, "ws://localhost:#{server.port}/ws",
      headers: %{"User-Agent" => "Playwright", "foo" => "bar"},
      timeout: 100
    )

    request = Task.await(request, :infinity)
    assert header(request, "user-agent") == "Playwright"
    assert header(request, "foo") == "bar"

    request = TestServer.wait_for_request(server, "/json/version/")

    BrowserType.connect_over_cdp(browser_type, "http://localhost:#{server.port}",
      headers: %{"User-Agent" => "Playwright", "foo" => "bar"},
      timeout: 100
    )

    request = Task.await(request, :infinity)
    assert header(request, "user-agent") == "Playwright"
    assert header(request, "foo") == "bar"
  end

  test "CD-014 should keep URL parameters when adding json/version", %{browser_type: browser_type, server: server} do
    request = TestServer.wait_for_request(server, "/browser/json/version/?foo=bar")
    BrowserType.connect_over_cdp(browser_type, "http://localhost:#{server.port}/browser/?foo=bar")
    Task.await(request, :infinity)
  end

  test "CD-015 should append /json/version with a slash if there isnt one", %{
    browser_type: browser_type,
    server: server
  } do
    request = TestServer.wait_for_request(server, "/browser/json/version/?foo=bar")
    BrowserType.connect_over_cdp(browser_type, "http://localhost:#{server.port}/browser?foo=bar")
    Task.await(request, :infinity)
  end

  test "CD-016 should send default User-Agent header with connect request", %{
    browser_type: browser_type,
    server: server
  } do
    request = TestServer.wait_for_web_socket_connection_request(server)

    BrowserType.connect_over_cdp(browser_type, "ws://localhost:#{server.port}/ws",
      headers: %{"foo" => "bar"},
      timeout: 100
    )

    request = Task.await(request, :infinity)
    # `getUserAgent()` of the driver (the test can't compute it): `Playwright/<version> (<os>) ...`.
    assert header(request, "user-agent") =~ ~r"^Playwright/#{Playwright.Driver.version()} \(.+\) "
    assert header(request, "foo") == "bar"
  end

  test "CD-017 should report all pages in an existing browser", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    for _ <- 1..3, do: BrowserContext.new_page!(hd(contexts))
    Browser.close!(cdp_browser)

    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    assert length(BrowserContext.pages(hd(Browser.contexts(cdp_browser2)))) == 3

    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  test "CD-018 should connect via https", %{
    browser_type: browser_type,
    https_server: https_server,
    playwright: playwright
  } do
    {browser_server, port} = launch_with_port(browser_type)
    json = json_version(playwright, port)

    TestServer.set_route(https_server, "/json/version/", fn conn -> Plug.Conn.send_resp(conn, 200, json) end)

    # test.skip(mode !== 'default'), process.env['NODE_TLS_REJECT_UNAUTHORIZED'] = '0': the driver
    # is another process, so a driver of its own started with it (playwright-python's way);
    # NODE_NO_WARNINGS for suppressCertificateWarning().
    browser_type =
      browser_type_with_env(:connect_over_cdp_https, [{"NODE_TLS_REJECT_UNAUTHORIZED", "0"}, {"NODE_NO_WARNINGS", "1"}])

    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "https://localhost:#{https_server.port}/")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    for _ <- 1..3, do: BrowserContext.new_page!(hd(contexts))
    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-019 should return valid browser from context.browser()", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    assert BrowserContext.browser(hd(contexts)) == cdp_browser

    context2 = Browser.new_context!(cdp_browser)
    assert BrowserContext.browser(context2) == cdp_browser

    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-055 should work with registered selector engines", %{browser_type: browser_type, playwright: playwright} do
    {browser_server, port} = launch_with_port(browser_type)
    existing = Browser.new_page!(browser_server)
    Page.set_content!(existing, "<div>existing</div>")
    Page.evaluate!(existing, "() => console.log(document.querySelector('div'))")

    Playwright.Selectors.register!(
      Playwright.selectors(playwright),
      "cdpTag",
      "({ query: (root, selector) => root.querySelector(selector), queryAll: (root, selector) => Array.from(root.querySelectorAll(selector)) })"
    )

    browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    context = hd(Browser.contexts(browser))
    assert Locator.text_content!(Page.locator(hd(BrowserContext.pages(context)), "cdpTag=div")) == "existing"
    page = BrowserContext.new_page!(context)
    Page.set_content!(page, "<div>hello</div>")
    assert Locator.text_content!(Page.locator(page, "cdpTag=div")) == "hello"
    Browser.close!(browser)
    Browser.close!(browser_server)
  end

  test "CD-056 should respect the test id attribute in strict mode errors", %{
    browser_type: browser_type,
    playwright: playwright
  } do
    {browser_server, port} = launch_with_port(browser_type)
    selectors = Playwright.selectors(playwright)

    try do
      Playwright.Selectors.set_test_id_attribute(selectors, "data-foo")
      browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
      page = BrowserContext.new_page!(hd(Browser.contexts(browser)))
      Page.set_content!(page, ~s(<button data-foo="a">x</button><button data-foo="b">x</button>))
      {:error, error} = Locator.click(Page.locator(page, "button"))
      assert error.message =~ "aka getByTestId('a')"
      Browser.close!(browser)
    after
      Playwright.Selectors.set_test_id_attribute(selectors, "data-testid")
      Browser.close!(browser_server)
    end
  end

  test "CD-020 should report an expected error when the endpointURL returns a non-expected status code", %{
    browser_type: browser_type,
    server: server
  } do
    TestServer.set_route(server, "/json/version/", fn conn ->
      Plug.Conn.send_resp(conn, 404, JSON.encode!(%{webSocketDebuggerUrl: "dont-use-me"}))
    end)

    {:error, error} = BrowserType.connect_over_cdp(browser_type, server.prefix)

    assert Exception.message(error) =~
             "Unexpected status 404 when connecting to #{server.prefix}/json/version/"
  end

  test "CD-021 should report an expected error when the endpoint URL JSON webSocketDebuggerUrl is undefined", %{
    browser_type: browser_type,
    server: server
  } do
    TestServer.set_route(server, "/json/version/", fn conn ->
      Plug.Conn.send_resp(conn, 200, JSON.encode!(%{}))
    end)

    {:error, error} = BrowserType.connect_over_cdp(browser_type, server.prefix)
    assert Exception.message(error) =~ "Invalid URL"
  end

  test "CD-022 should connect to an existing cdp session when passed as a first argument", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-023 should use proxy with connectOverCDP", %{browser_type: browser_type, server: server} do
    TestServer.set_route(server, "/target.html", fn conn ->
      Plug.Conn.send_resp(conn, 200, "<html><title>Served by the proxy</title></html>")
    end)

    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    context = Browser.new_context!(cdp_browser, proxy: %{server: "localhost:#{server.port}"})
    page = BrowserContext.new_page!(context)
    Page.goto!(page, "http://non-existent.test/target.html")
    assert Page.title!(page) == "Served by the proxy"
    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  # test.skip(mode !== 'default'), process.env.HTTP_PROXY = proxyServer.URL: the driver is another
  # process, so a driver of its own started with it (playwright-python's way).
  test "CD-024 should use env proxy with connectOverCDP discovery request", %{
    server: server,
    proxy_server: proxy_server
  } do
    TestProxy.forward_to(proxy_server, server.port)

    browser_type = browser_type_with_env(:connect_over_cdp_env_proxy, [{"HTTP_PROXY", proxy_server.url}])
    {:error, error} = BrowserType.connect_over_cdp(browser_type, server.prefix)
    assert Exception.message(error) =~ "Unexpected status 404 when connecting to #{server.prefix}/json/version/"
    assert TestProxy.request_urls(proxy_server) == ["#{server.prefix}/json/version/"]
  end

  test "CD-025 should send target Host header when using env HTTP proxy with connectOverCDP", %{
    server: server,
    proxy_server: proxy_server
  } do
    TestProxy.forward_to(proxy_server, server.port)

    browser_type = browser_type_with_env(:connect_over_cdp_env_proxy_host, [{"HTTP_PROXY", proxy_server.url}])
    {:error, error} = BrowserType.connect_over_cdp(browser_type, server.prefix)
    assert Exception.message(error) =~ "Unexpected status 404 when connecting to #{server.prefix}/json/version/"
    assert TestProxy.request_hosts(proxy_server) == [server.host]
  end

  test "CD-026 should be able to connect via localhost", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://localhost:#{port}")
    contexts = Browser.contexts(cdp_browser)
    assert length(contexts) == 1
    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-027 emulate media should not be affected by second connectOverCDP with noDefaults", %{
    browser_type: browser_type
  } do
    {browser_server, port} = launch_with_port(browser_type)
    is_print = fn page -> Page.evaluate!(page, "() => matchMedia('print').matches") end

    browser1 = BrowserType.connect_over_cdp!(browser_type, "http://localhost:#{port}")
    context1 = Browser.new_context!(browser1)
    page1 = BrowserContext.new_page!(context1)
    Page.emulate_media!(page1, media: :print)
    assert is_print.(page1) == true
    browser2 = BrowserType.connect_over_cdp!(browser_type, "http://localhost:#{port}", no_defaults: true)
    assert is_print.(page1) == true

    [browser1, browser2]
    |> Enum.map(&Promise.async(fn -> Browser.close!(&1) end))
    |> Promise.all()
    |> Promise.await!()

    Browser.close!(browser_server)
  end

  @tag :tmp_dir
  test "CD-028 should allow tracing over cdp session", %{browser_type: browser_type, tmp_dir: tmp_dir} do
    # test.skip(trace === 'on');  -- tracing is off
    {_browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    [context] = Browser.contexts(cdp_browser)
    Tracing.start!(BrowserContext.tracing(context), screenshots: true, snapshots: true)
    page = BrowserContext.new_page!(context)
    Page.evaluate!(page, "() => 2 + 2")
    trace_zip = Path.join(tmp_dir, "trace.zip")
    Tracing.stop!(BrowserContext.tracing(context), path: trace_zip)
    Browser.close!(cdp_browser)
    assert File.exists?(trace_zip)
  end

  test "CD-029 setInputFiles should preserve lastModified timestamp", %{browser_type: browser_type, asset: asset} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    [context] = Browser.contexts(cdp_browser)
    page = BrowserContext.new_page!(context)
    Page.set_content!(page, "<input type=file multiple=true/>")
    input = Page.locator(page, "input")
    files = ["file-to-upload.txt", "file-to-upload-2.txt"]
    Locator.set_input_files!(input, Enum.map(files, asset))
    assert Locator.evaluate!(input, "e => [...e.files].map(f => f.name)") == files
    timestamps = Locator.evaluate!(input, "e => [...e.files].map(f => f.lastModified)")

    # Whole-second mtimes, exact here: the assets come from the release tarball (`Math.round(mtimeMs)`).
    expected_timestamps =
      Enum.map(files, fn file -> File.stat!(asset.(file), time: :posix).mtime * 1000 end)

    # On Linux browser sometimes reduces the timestamp by 1ms: 1696272058110.0715  -> 1696272058109 or even
    # rounds it to seconds in WebKit: 1696272058110 -> 1696272058000.
    for {timestamp, expected} <- Enum.zip(timestamps, expected_timestamps),
        do: assert(abs(timestamp - expected) <= 1000)

    Browser.close!(cdp_browser)
    Browser.close!(browser_server)
  end

  test "CD-030 setInputFiles should use local path when isLocal is set"

  test "CD-031 should print custom ws close error", %{browser_type: browser_type, server: server} do
    TestServer.once_web_socket_connection(server, fn ws ->
      TestServer.WebSocket.on(ws, :message, fn -> TestServer.WebSocket.close(ws, 4123, "Oh my!") end)
    end)

    {:error, error} = BrowserType.connect_over_cdp(browser_type, "ws://localhost:#{server.port}/ws")
    assert Exception.message(error) =~ "Browser logs:\n\nOh my!\n"
  end

  test "CD-032 should not reuse utility worlds between two clients"

  test "CD-033 should get title and URL of existing page", %{browser_type: browser_type, server: server} do
    {browser_server, port} = launch_with_port(browser_type)
    cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    [context] = Browser.contexts(cdp_browser)
    page = BrowserContext.new_page!(context)
    Page.goto!(page, server.empty_page)
    Page.evaluate!(page, "() => document.title = 'my title'")

    cdp_browser2 = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
    [context] = Browser.contexts(cdp_browser2)
    [page] = BrowserContext.pages(context)
    assert Page.url(page) == server.empty_page
    assert Page.title!(page) == "my title"

    Browser.close!(cdp_browser)
    Browser.close!(cdp_browser2)
    Browser.close!(browser_server)
  end

  # issue: https://github.com/microsoft/playwright/issues/43715
  test "CD-034 should skip default overrides with noDefaults", %{browser_type: browser_type, server: server} do
    {_browser_server, port} = launch_with_port(browser_type)
    browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/", no_defaults: true)
    default_context = hd(Browser.contexts(browser))
    page = BrowserContext.new_page!(default_context)

    # Browser.setDownloadBehavior was not sent, so no Playwright download event fires.
    TestServer.set_route(server, "/download", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "application/octet-stream")
      |> Plug.Conn.put_resp_header("content-disposition", "attachment; filename=file.txt")
      |> Plug.Conn.send_resp(200, "Hello world")
    end)

    Page.set_content!(page, ~s(<a href="#{server.prefix}/download">download</a>))
    test = self()
    Page.on(page, :download, fn _ -> send(test, :saw_download) end)
    Page.click!(page, "a")
    Page.wait_for_timeout!(page, 500)
    refute_received :saw_download

    Browser.close!(browser)
  end

  test "CD-035 noDefaults should not affect new contexts", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/", no_defaults: true)

    # New contexts should still get normal Playwright defaults.
    new_context = Browser.new_context!(browser)
    page = BrowserContext.new_page!(new_context)
    has_focus = Page.evaluate!(page, "() => document.hasFocus()")
    assert has_focus == true

    BrowserContext.close!(new_context)
    Browser.close!(browser)
    Browser.close!(browser_server)
  end

  test "CD-058 should click in a background page with noDefaults", %{browser_type: browser_type} do
    {browser_server, port} = launch_with_port(browser_type)
    browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/", no_defaults: true)
    context = hd(Browser.contexts(browser))
    page = BrowserContext.new_page!(context)
    Page.set_content!(page, ~s(<button onclick="this.textContent = 'Clicked'">Click me</button>))
    other = BrowserContext.new_page!(context)
    Page.bring_to_front!(other)
    Locator.click!(Page.get_by_role(page, "button"), timeout: 5000)
    Expect.to_have_text!(Page.get_by_role(page, "button"), "Clicked")
    Browser.close!(browser)
    Browser.close!(browser_server)
  end

  test "CD-036 should connect over CDP using a ConnectionTransport"

  test "CD-054 should not wait for a busy page longer than maxPageAttachTime", %{
    browser_type: browser_type,
    server: server
  } do
    {browser_server, port} = launch_with_port(browser_type, ["--site-per-process"])
    endpoint = "http://127.0.0.1:#{port}/"
    browser1 = BrowserType.connect_over_cdp!(browser_type, endpoint)
    context1 = hd(Browser.contexts(browser1))
    page = BrowserContext.new_page!(context1)
    Page.goto!(page, server.cross_process_prefix <> "/title.html")
    busy = BrowserContext.new_page!(context1)
    Page.goto!(busy, server.empty_page)
    started = Page.wait_for_event(busy, :console, fn message -> Playwright.ConsoleMessage.text(message) == "busy" end)

    Runtime.Promise.void(fn ->
      Page.evaluate(busy, "() => { console.log('busy'); const start=Date.now(); while (Date.now()-start < 5000) {} }")
    end)

    Promise.await!(started)
    # deviation: upstream's `as any` passes an internal option outside the facade.
    browser2 =
      Runtime.Facade.async!("browserType.connectOverCDP", fn ->
        Playwright.Client.BrowserType.connect_over_cdp(browser_type, endpoint, %{maxPageAttachTime: 500})
      end)

    context2 = hd(Browser.contexts(browser2))
    pages = BrowserContext.pages(context2)
    assert Enum.map(pages, &Page.url/1) == [server.cross_process_prefix <> "/title.html"]
    assert Page.title!(hd(pages)) == "Woof-Woof"
    busy2 = BrowserContext.wait_for_event!(context2, :page)
    assert Page.url(busy2) == server.empty_page
    assert Page.evaluate!(busy2, "() => 1 + 1") == 2
    Browser.close!(browser2)
    Browser.close!(browser1)
    Browser.close!(browser_server)
  end

  @tag :tmp_dir
  test "CD-057 should connect to an existing page that activated a prerender", %{
    browser_type: browser_type,
    server: server,
    playwright: playwright,
    tmp_dir: tmp_dir
  } do
    alias Playwright.RemoteServer.ChildProcess

    TestServer.set_route(server, "/prerender-a.html", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "text/html")
      |> Plug.Conn.send_resp(200, """
      <script type="speculationrules">{"prerender":[{"source":"list","urls":["/prerender-b.html"]}]}</script>
      <a id="go" href="/prerender-b.html">go</a>
      <script>setTimeout(() => go.click(), 1000)</script>
      """)
    end)

    TestServer.set_route(server, "/prerender-b.html", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("content-type", "text/html")
      |> Plug.Conn.send_resp(200, ~s|<title>Page B</title><button onclick="alert('hi')">button</button>|)
    end)

    # Prerender must activate before the first DevTools connection.
    process = ChildProcess.start_chromium(browser_type, tmp_dir)
    on_exit(fn -> ChildProcess.stop(process) end)

    host =
      ChildProcess.await(process, fn output ->
        case Regex.run(~r|DevTools listening on ws://([^/]+)/|, output) do
          [_, host] -> {:ok, host}
          nil -> nil
        end
      end)

    endpoint = "http://#{host}/"
    request = APIRequest.new_context!(Playwright.request(playwright))

    %{"id" => id} =
      APIRequestContext.put!(request, endpoint <> "json/new?" <> server.prefix <> "/prerender-a.html")
      |> APIResponse.json!()

    url = server.prefix <> "/prerender-b.html"

    Expect.poll!(
      fn ->
        targets = APIRequestContext.get!(request, endpoint <> "json/list") |> APIResponse.json!()
        Enum.find(targets, &(&1["id"] == id))["url"]
      end,
      &assert(&1 == url)
    )

    APIRequestContext.dispose!(request)
    browser = BrowserType.connect_over_cdp!(browser_type, endpoint)
    context = hd(Browser.contexts(browser))
    page = Enum.find(BrowserContext.pages(context), &(Page.url(&1) == url))
    assert page
    assert Page.title!(page) == "Page B"
    assert Page.evaluate!(page, "() => performance.getEntriesByType('navigation')[0].activationStart") > 0
    assert Locator.bounding_box!(Page.locator(page, "button"))
    session = BrowserContext.new_cdp_session!(context, Page.main_frame(page))
    assert CDPSession.send!(session, "Runtime.evaluate", %{expression: "document.title"})["result"]["value"] == "Page B"
    dialog = Page.wait_for_event(page, :dialog)
    click = Runtime.Promise.async(fn -> Locator.click!(Page.locator(page, "button")) end)
    dialog = Promise.await!(dialog)
    assert Playwright.Dialog.message(dialog) == "hi"
    Playwright.Dialog.dismiss!(dialog)
    Runtime.Promise.await(click)
    Browser.close!(browser)
  end

  # issue: https://github.com/microsoft/playwright/issues/43638
  # issue: https://issues.chromium.org/issues/578393908
  @tag skip: "upstream fixme: test.fixme (no reason given)"
  test "CD-053 should connect when another client inspects a terminated shared worker", %{
    browser_type: browser_type,
    server: server
  } do
    {browser, port} = launch_with_port(browser_type)

    try do
      # Another client inspects the shared worker.
      page = Browser.new_page!(browser)
      inspector = Browser.new_browser_cdp_session!(browser)
      test_pid = self()

      CDPSession.on(inspector, "Target.targetCreated", fn event ->
        if event["targetInfo"]["type"] == "shared_worker",
          do: send(test_pid, {:worker_created, event["targetInfo"]["targetId"]})
      end)

      CDPSession.send!(inspector, "Target.setDiscoverTargets", %{discover: true})
      Page.goto!(page, server.prefix <> "/shared-worker/shared-worker.html")
      assert Page.evaluate!(page, "window.sharedWorkerResponsePromise") == "echo:hello"
      assert_receive {:worker_created, worker_target_id}
      CDPSession.send!(inspector, "Target.attachToTarget", %{targetId: worker_target_id, flatten: true})

      # The last client of the shared worker goes away, so the worker is terminated.
      # The inspector stays attached, so the worker target lingers without a browser context.
      Page.close!(page)

      Expect.poll!(
        fn ->
          %{"targetInfos" => target_infos} = CDPSession.send!(inspector, "Target.getTargets")
          Enum.any?(target_infos, &(&1["targetId"] == worker_target_id))
        end,
        &assert(&1 == false)
      )

      # A new client auto-attaches to the lingering worker target.
      cdp_browser = BrowserType.connect_over_cdp!(browser_type, "http://127.0.0.1:#{port}/")
      page2 = BrowserContext.new_page!(hd(Browser.contexts(cdp_browser)))
      assert Page.evaluate!(page2, "1 + 1") == 2
      Browser.close!(cdp_browser)
    after
      Browser.close!(browser)
    end
  end
end
