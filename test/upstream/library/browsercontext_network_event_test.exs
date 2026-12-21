# Copyright 2018 Google Inc. All rights reserved.
# Modifications copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Library.BrowsercontextNetworkEventTest do
  @upstream "tests/library/browsercontext-network-event.spec.ts"
  use Playwright.UpstreamCase, async: true

  alias Playwright.BrowserContext
  alias Playwright.Frame
  alias Playwright.Page
  alias Playwright.Promise
  alias Playwright.Request
  alias Playwright.Response
  alias Playwright.Runtime
  alias Playwright.TestServer

  @moduletag :page

  defp received(tag, acc \\ []) do
    receive do
      {^tag, value} -> received(tag, [value | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "NE-121 BrowserContext.Events.Request", %{context: context, server: server} do
    test = self()
    page = BrowserContext.new_page!(context)
    BrowserContext.on(context, :request, fn request -> send(test, {:request, request}) end)
    Page.goto!(page, server.empty_page)
    Page.set_content!(page, "<a target=_blank rel=noopener href=\"/one-style.html\">yo</a>")
    page1 = BrowserContext.expect_page!(context, fn -> Page.click!(page, "a") end)
    Page.wait_for_load_state!(page1)
    urls = Enum.map(received(:request), &Request.url/1)

    assert urls == [
             server.empty_page,
             "#{server.prefix}/one-style.html",
             "#{server.prefix}/one-style.css"
           ]
  end

  test "NE-122 BrowserContext.Events.Response", %{context: context, server: server} do
    test = self()
    page = BrowserContext.new_page!(context)
    BrowserContext.on(context, :response, fn response -> send(test, {:response, response}) end)
    Page.goto!(page, server.empty_page)
    Page.set_content!(page, "<a target=_blank rel=noopener href=\"/one-style.html\">yo</a>")
    page1 = BrowserContext.expect_page!(context, fn -> Page.click!(page, "a") end)
    Page.wait_for_load_state!(page1)
    urls = Enum.map(received(:response), &Response.url/1)

    assert urls == [
             server.empty_page,
             "#{server.prefix}/one-style.html",
             "#{server.prefix}/one-style.css"
           ]
  end

  test "NE-123 BrowserContext.Events.RequestFailed", %{context: context, server: server} do
    test = self()

    # res.connection.destroy(): kill the connection's handler process.
    TestServer.set_route(server, "/one-style.css", fn conn ->
      Plug.Conn.put_resp_header(conn, "content-type", "text/css")
      Process.exit(self(), :kill)
    end)

    page = BrowserContext.new_page!(context)
    BrowserContext.on(context, :request_failed, fn request -> send(test, {:request_failed, request}) end)
    Page.goto!(page, server.prefix <> "/one-style.html")
    failed_requests = received(:request_failed)
    assert length(failed_requests) == 1
    assert Request.url(hd(failed_requests)) =~ "one-style.css"
    assert Request.response!(hd(failed_requests)) == nil
    assert Request.resource_type(hd(failed_requests)) == "stylesheet"
    assert Request.frame(hd(failed_requests))
  end

  test "NE-124 BrowserContext.Events.RequestFinished", %{context: context, server: server} do
    page = BrowserContext.new_page!(context)
    request_finished = BrowserContext.wait_for_event(context, :request_finished)
    response = Page.goto!(page, server.empty_page)
    Promise.await!(request_finished)
    request = Response.request(response)
    assert Request.url(request) == server.empty_page
    assert Request.response!(request)
    assert Request.frame(request) == Page.main_frame(page)
    assert Frame.url(Request.frame(request)) == server.empty_page
    assert Request.failure(request) == nil
  end

  test "NE-125 should fire events in proper order", %{context: context, server: server} do
    test = self()
    page = BrowserContext.new_page!(context)
    BrowserContext.on(context, :request, fn _ -> send(test, {:event, "request"}) end)
    BrowserContext.on(context, :response, fn _ -> send(test, {:event, "response"}) end)
    BrowserContext.on(context, :request_finished, fn _ -> send(test, {:event, "requestfinished"}) end)
    request_finished = BrowserContext.wait_for_event(context, :request_finished)
    Page.goto!(page, server.empty_page)
    Promise.await!(request_finished)

    assert received(:event) == [
             "request",
             "response",
             "requestfinished"
           ]
  end

  @headless Playwright.TestBrowser.headless()
  @tag skip:
         if(@headless and @browser_name != "firefox",
           do: "upstream skip: headless browsers, except firefox, do not request favicons"
         ) ||
           if(not @headless and @browser_name == "webkit",
             do: "upstream skip: headed webkit does not have a favicon feature"
           )
  @tag :headed
  test "NE-126 should not fire events for favicon or favicon redirects", %{context: context, page: page, server: server} do
    favicon = "/no-cache/favicon.ico"
    hashed_favicon_url = "/favicon-hashed.ico"
    image_path = "/fakeimage.png"
    page_path = "/page.html"
    TestServer.set_redirect(server, favicon, hashed_favicon_url)

    TestServer.set_route(server, page_path, fn conn ->
      Plug.Conn.send_resp(conn, 200, """

      <!DOCTYPE html>
      <html>
        <head>
          <meta charset="utf-8">
          <link rel="icon" type="image/svg+xml" href="#{favicon}">
          <title>SVG Favicon Test</title>
        </head>
        <body>
          <img src="#{image_path}" alt="my fake image">
        </body>
      </html>
      """)
    end)

    test = self()
    BrowserContext.on(context, :request, &send(test, {:event, Request.url(&1)}))
    BrowserContext.on(context, :response, &send(test, {:event, Response.url(&1)}))
    BrowserContext.on(context, :request_finished, &send(test, {:event, Request.url(&1)}))

    favicon_request = TestServer.wait_for_request(server, favicon)
    hashed_favicon_request = TestServer.wait_for_request(server, hashed_favicon_url)
    Page.goto!(page, server.prefix <> "/page.html")
    Task.await_many([favicon_request, hashed_favicon_request], :infinity)

    events = received(:event)
    assert Enum.any?(events, &String.contains?(&1, page_path))
    assert Enum.any?(events, &String.contains?(&1, image_path))
    refute Enum.any?(events, &String.contains?(&1, favicon))
    refute Enum.any?(events, &String.contains?(&1, hashed_favicon_url))
  end

  test "NE-127 should reject response.finished if context closes", %{page: page, server: server} do
    Page.goto!(page, server.empty_page)

    TestServer.set_route(server, "/get", fn conn ->
      # In Firefox, |fetch| will be hanging until it receives |Content-Type| header
      # from server.
      conn =
        conn
        |> Plug.Conn.put_resp_header("content-type", "text/plain; charset=utf-8")
        |> Plug.Conn.send_chunked(200)

      {:ok, _conn} = Plug.Conn.chunk(conn, "hello ")
      Process.sleep(:infinity)
    end)

    # send request and wait for server response
    page_response =
      Page.expect_event!(page, :response, fn ->
        Page.evaluate!(page, "() => fetch('./get', { method: 'GET' })")
      end)

    finish_promise = Runtime.Promise.async(fn -> Response.finished(page_response) end)
    BrowserContext.close!(Page.context(page))
    {:error, error} = Runtime.Promise.await(finish_promise)
    assert error.message =~ "closed"
  end

  test "NE-144 should not wait for navigation after background cache revalidation", %{context: context, server: server} do
    Playwright.TestServer.set_route(server, "/swr.html", fn conn ->
      conn =
        conn
        |> Plug.Conn.put_resp_header("content-type", "text/html")
        |> Plug.Conn.put_resp_header("cache-control", "s-maxage=900, stale-while-revalidate=31535100")
        |> Plug.Conn.put_resp_header("etag", ~s("v1"))

      if Plug.Conn.get_req_header(conn, "if-none-match") == [~s("v1")],
        do: Plug.Conn.send_resp(conn, 304, ""),
        else: Plug.Conn.send_resp(conn, 200, "<h1>Hello</h1>")
    end)

    page1 = BrowserContext.new_page!(context)
    Page.goto!(page1, server.prefix <> "/swr.html")
    page2 = BrowserContext.new_page!(context)
    Page.goto!(page2, server.prefix <> "/swr.html")
    Page.wait_for_timeout!(page2, 1000)
    Playwright.Expect.to_have_text!(Page.locator(page2, "h1"), "Hello")
  end
end
