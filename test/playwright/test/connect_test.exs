defmodule Playwright.Test.ConnectTest do
  # `connect_options`: pooled browsers on a `run-server` (Playwright Test's `connectOptions`), on
  # fake tests as in `Playwright.Test.ArtifactsTest`.
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.Page
  alias Playwright.RemoteServer.RunServer
  alias Playwright.Test.BrowserPool
  alias Playwright.Test.Pool
  alias Playwright.Test.Results
  alias Playwright.TestServer

  @moduletag timeout: 60_000

  setup_all do
    # Owned by the `setup_all` process: it runs until the module ends.
    server = RunServer.start()
    on_exit(fn -> RunServer.close(server) end)
    %{ws_endpoint: RunServer.ws_endpoint(server)}
  end

  @doc false
  def on_start(playwright, pid), do: send(pid, {:on_start, playwright})

  # A registered test with `tags` (the modes), in a process of its own; `run.(fun)` runs `fun`
  # in a process with it in `$callers`.
  defp fake_test(tags) do
    parent = self()
    name = "t#{System.unique_integer([:positive])}"

    pid =
      spawn(fn ->
        # The tags as `Playwright.Test.use/1`'s.
        context =
          Map.merge(Map.new(Playwright.Test.use(Enum.to_list(tags))), %{
            test_pid: self(),
            module: __MODULE__,
            test: :"test #{name}",
            file: __ENV__.file,
            line: 1,
            "playwright.test": :marked
          })

        send(parent, {:registered, Playwright.Test.__register__(context)})

        receive do
          :end ->
            Results.notify({:passed, self()})
            exit(:shutdown)
        end
      end)

    assert_receive {:registered, test}
    on_exit(fn -> File.rm_rf!(test.output_dir) end)

    # Its holds released, also when the test fails before the fake test's end.
    on_exit(fn ->
      Process.exit(pid, :kill)
      Pool.release(pid)
    end)

    run = fn fun ->
      Task.await(
        Task.async(fn ->
          Process.put(:"$callers", [pid])
          fun.()
        end),
        30_000
      )
    end

    %{pid: pid, dir: test.output_dir, run: run}
  end

  defp finish(test) do
    ref = Process.monitor(test.pid)
    send(test.pid, :end)
    assert_receive {:DOWN, ^ref, :process, _, _}
    capture_io(fn -> Playwright.Test.__finish__(test.pid, 10_000) end)
  end

  test "a connected browser: on_start on the driver, connected again if lost, the context defaults and the recording",
       %{ws_endpoint: ws_endpoint} do
    opts = [connect_options: [ws_endpoint: ws_endpoint], on_start: {__MODULE__, :on_start, [self()]}]
    test = fake_test(%{trace: :on, screenshot: :on})

    lost = test.run.(fn -> BrowserPool.browser(opts) end)

    assert_receive {:on_start, playwright}
    assert BrowserPool.playwright(lost) == playwright
    # A connection of its own.
    assert lost.conn != playwright.conn

    # A lost one is connected again by the scope's next call.
    Browser.close!(lost)
    browser = test.run.(fn -> BrowserPool.browser(opts) end)
    assert browser != lost and Browser.is_connected(browser)
    assert test.run.(fn -> BrowserPool.browser(opts) end) == browser
    refute_received {:on_start, _}

    test.run.(fn ->
      page = BrowserContext.new_page!(Browser.new_context!(browser))
      Page.set_content!(page, "<h1>REMOTE</h1>")
      assert Page.evaluate!(page, "[navigator.language, innerWidth, innerHeight]") == ["en-US", 1280, 720]
    end)

    finish(test)
    assert Enum.sort(File.ls!(test.dir)) == ["test-finished-1.png", "trace.zip"]
    trace = Playwright.Utils.parse_trace_raw(Path.join(test.dir, "trace.zip"), browser)
    assert Enum.any?(trace.events, &(JSON.encode!(&1) =~ "REMOTE"))
  end

  test "the launch options go in x-playwright-launch-options, ASCII only; the caller's headers win" do
    server = TestServer.server(start_supervised!({TestServer, dir_path: System.tmp_dir!()}))
    ws_endpoint = "ws://localhost:#{server.port}/ws"
    launch_options = [headless: true, slow_mo: 1, env: %{"NAME" => "Zoë 😀"}, timeout: :infinity]

    # No connect timeout: the server closes the socket on the client's first message, so the
    # connect fails only once the server has the request, however slowly the driver connects.
    connect_options = [ws_endpoint: ws_endpoint, headers: %{"foo" => "bar"}]
    assert_connect_closed(server, fn -> browser(launch_options, connect_options) end)
    assert_receive {:request, request}
    [header] = Plug.Conn.get_req_header(request, "x-playwright-launch-options")
    assert Plug.Conn.get_req_header(request, "foo") == ["bar"]
    assert header =~ ~S(Zo\u00eb \ud83d\ude00)

    assert JSON.decode!(header) == %{
             "headless" => true,
             "slowMo" => 1,
             "env" => [%{"name" => "NAME", "value" => "Zoë 😀"}],
             "ignoreAllDefaultArgs" => false,
             "timeout" => 0
           }

    headers = %{"x-playwright-launch-options" => "{}"}
    assert_connect_closed(server, fn -> browser(launch_options, Keyword.put(connect_options, :headers, headers)) end)
    assert_receive {:request, request}
    assert Plug.Conn.get_req_header(request, "x-playwright-launch-options") == ["{}"]
  end

  # The connection request goes to the test process; the socket closes on the first message.
  defp assert_connect_closed(server, fun) do
    test = self()

    TestServer.once_web_socket_connection(server, fn ws, request ->
      send(test, {:request, request})

      TestServer.WebSocket.on(ws, :message, fn _message ->
        TestServer.WebSocket.close(ws, 4123, "Closed by the test")
      end)
    end)

    assert Exception.message(catch_error(fun.())) =~ "Closed by the test"
  end

  defp browser(launch_options, connect_options),
    do: BrowserPool.browser(launch_options: launch_options, connect_options: connect_options)
end
