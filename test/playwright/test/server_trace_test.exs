defmodule Playwright.Test.ServerTraceTest do
  # `Playwright.Test.ServerTrace` on fake tests (as `Playwright.Test.ArtifactsTest`'s): an app on
  # `Playwright.TestServer` whose request processes adopt the test a header names, as Fluffy's
  # sandbox callback does with the Ecto sandbox's owner.
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.Page
  alias Playwright.Test.BrowserPool
  alias Playwright.Test.Pool
  alias Playwright.Test.Results
  alias Playwright.Test.ServerTrace
  alias Playwright.TestServer

  require Logger

  setup_all do
    dir = Path.join(System.tmp_dir!(), "server-trace-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    server = TestServer.server(ExUnit.Callbacks.start_supervised!({TestServer, dir_path: dir}))
    %{browser: BrowserPool.browser(), server: server}
  end

  # A registered test with `tags`, in a process of its own: `run_in_test.(fun)` runs `fun` in
  # it, `run.(fun)` in a process with it in `$callers`.
  defp fake_test(tags) do
    parent = self()
    name = "t#{System.unique_integer([:positive])}"

    pid =
      spawn(fn ->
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
        loop()
      end)

    assert_receive {:registered, test}
    on_exit(fn -> File.rm_rf!(test.output_dir) end)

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

    run_in_test = fn fun ->
      send(pid, {:run, self(), fun})
      assert_receive {:ran, result}, 30_000
      result
    end

    %{pid: pid, dir: test.output_dir, run: run, run_in_test: run_in_test}
  end

  defp loop do
    receive do
      {:run, from, fun} ->
        send(from, {:ran, fun.()})
        loop()

      {:end, messages, reason} ->
        for message <- messages, do: Results.notify(message.(self()))
        exit(reason)
    end
  end

  defp finish(test, messages, reason) do
    ref = Process.monitor(test.pid)
    send(test.pid, {:end, messages, reason})
    assert_receive {:DOWN, ^ref, :process, _, _}
    capture_io(fn -> Playwright.Test.__finish__(test.pid, 10_000) end)
  end

  defp passed, do: &{:passed, &1}
  defp failed, do: &{:failed, &1, {:error, %RuntimeError{message: "on purpose"}, []}}

  defp test_trace(test) do
    {:ok, files} = :zip.unzip(String.to_charlist(Path.join(test.dir, "trace.zip")), [:memory])
    {_, data} = List.keyfind(files, ~c"test.trace", 0)
    data |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
  end

  defp header(pid), do: pid |> :erlang.term_to_binary() |> Base.url_encode64()

  # The app: a request adopts the test of its `x-test` header (or forgets without one), logs,
  # and reports spans as a telemetry handler would.
  defp route(server, path, fun) do
    TestServer.set_route(server, path, fn conn ->
      case Plug.Conn.get_req_header(conn, "x-test") do
        [encoded] -> ServerTrace.adopt(encoded |> Base.url_decode64!() |> :erlang.binary_to_term())
        [] -> ServerTrace.forget()
      end

      span = ServerTrace.start_span()
      conn = fun.(conn)
      ServerTrace.stop_span(span, "#{conn.method} #{conn.request_path} #{conn.status}", params: [status: conn.status])
      conn
    end)
  end

  defp new_page(browser, owner, server) do
    context = Browser.new_context!(browser, extra_http_headers: %{"x-test" => header(owner)})
    page = BrowserContext.new_page!(context)
    Page.goto!(page, server.empty_page)
    page
  end

  test "the log lines take the console's formatter, whichever it is" do
    alias Playwright.Test.ServerTrace.LoggerHandler

    erlang = {:logger_formatter, %{single_line: true}}
    assert LoggerHandler.formatter({:ok, %{formatter: erlang}}) == erlang
    assert LoggerHandler.formatter({:ok, %{formatter: {Logger.Formatter, :config}}}) == {Logger.Formatter, :config}
    # No default handler: Elixir's console format.
    assert {Logger.Formatter, %Logger.Formatter{}} = LoggerHandler.formatter({:error, {:not_found, :default}})
  end

  test "outside a traced test, everything is a no-op" do
    assert ServerTrace.adopt(self()) == nil
    refute ServerTrace.tracing?()
    assert ServerTrace.start_span() == nil
    assert ServerTrace.stop_span(nil, "title") == :ok
    assert ServerTrace.span("title", System.monotonic_time(), System.monotonic_time()) == :ok
    assert ServerTrace.forget() == :ok
  end

  test "a test that doesn't trace adopts nothing", %{browser: browser, server: server} do
    test = fake_test(%{trace: :off})
    test_pid = self()

    route(server, "/untraced", fn conn ->
      send(test_pid, {:tracing?, ServerTrace.tracing?()})
      Plug.Conn.send_resp(conn, 200, "")
    end)

    test.run.(fn -> Page.goto!(new_page(browser, test.pid, server), server.prefix <> "/untraced") end)
    assert_receive {:tracing?, false}
    finish(test, [passed()], :shutdown)
    refute File.exists?(Path.join(test.dir, "trace.zip"))
  end

  test "the server's log lines and spans, nested under the browser action in flight", %{
    browser: browser,
    server: server
  } do
    test = fake_test(%{trace: :on})

    route(server, "/hogwarts", fn conn ->
      Logger.info("Sorting Hat consulted")
      inner = ServerTrace.start_span()
      Logger.warning("Peeves in the corridor")
      ServerTrace.stop_span(inner, "SELECT * FROM houses", params: %{house: :gryffindor})
      # A process of the adopted one's: the same test.
      Task.await(Task.async(fn -> Logger.error("Troll in the dungeon") end))
      ServerTrace.span("cast Lumos", System.monotonic_time() - 1_000_000, System.monotonic_time(), error: "Wand broke")
      Plug.Conn.send_resp(conn, 500, "")
    end)

    test.run.(fn ->
      page = new_page(browser, test.pid, server)
      Page.goto!(page, server.prefix <> "/hogwarts")
    end)

    finish(test, [failed()], :shutdown)
    events = test_trace(test)

    goto =
      Enum.find(events, &(&1["type"] == "before" and &1["title"] =~ "Navigate" and &1["params"]["url"] =~ "/hogwarts"))

    request = Enum.find(events, &(&1["type"] == "before" and &1["title"] == "GET /hogwarts 500"))
    query = Enum.find(events, &(&1["type"] == "before" and &1["title"] == "SELECT * FROM houses"))
    lumos = Enum.find(events, &(&1["type"] == "before" and &1["title"] == "cast Lumos"))

    assert request["parentId"] == goto["callId"]
    assert request["params"] == %{"status" => "500"}
    assert query["parentId"] == request["callId"]
    assert query["params"] == %{"house" => ":gryffindor"}
    assert lumos["parentId"] == request["callId"]

    assert %{"error" => %{"message" => "Wand broke"}} =
             Enum.find(events, &(&1["type"] == "after" and &1["callId"] == lumos["callId"]))

    assert query["startTime"] >= request["startTime"]

    lines = for %{"type" => type, "text" => text} <- events, type in ["stdout", "stderr"], do: {type, text}
    assert [{"stdout", info}, {"stdout", warning}, {"stderr", error}] = lines
    assert info =~ "[info] Sorting Hat consulted"
    assert warning =~ "Peeves in the corridor"
    assert error =~ "Troll in the dungeon"

    # The attachment and error-context.md, without the console's colors.
    attach = Enum.find(events, &(&1["type"] == "after" and match?([%{"name" => "server-log"}], &1["attachments"])))
    assert attach
    context = File.read!(Path.join(test.dir, "error-context.md"))
    assert [_, log] = String.split(context, "# Server log\n\n```\n")

    assert log =~
             ~r/\[info\] Sorting Hat consulted\n.*\[warning\] Peeves in the corridor\n.*\[error\] Troll in the dungeon\n```$/

    refute log =~ "\e["
  end

  test "each test gets its own processes' lines, also when they overlap", %{browser: browser, server: server} do
    tests = for name <- ~w(harry ron hermione), do: {name, fake_test(%{trace: :on})}

    for {name, _test} <- tests do
      route(server, "/owl-#{name}", fn conn ->
        Logger.info("owl for #{name}")
        Plug.Conn.send_resp(conn, 200, "")
      end)
    end

    tests
    |> Task.async_stream(
      fn {name, test} ->
        test.run.(fn ->
          page = new_page(browser, test.pid, server)
          for _ <- 1..5, do: Page.goto!(page, server.prefix <> "/owl-#{name}")
        end)
      end,
      timeout: 60_000
    )
    |> Stream.run()

    for {name, test} <- tests do
      finish(test, [passed()], :shutdown)
      texts = for %{"type" => "stdout", "text" => text} <- test_trace(test), do: text
      assert length(texts) == 5
      assert Enum.all?(texts, &(&1 =~ "owl for #{name}"))
    end
  end

  test "adopts the test through a process with it in $callers or $ancestors" do
    test = fake_test(%{trace: :on})
    # As the Ecto sandbox owner: an `Agent` the test starts.
    owner = test.run_in_test.(fn -> elem(Agent.start(fn -> nil end), 1) end)
    task = test.run.(fn -> self() end)

    assert Task.await(Task.async(fn -> ServerTrace.adopt(owner) end)) == test.pid
    assert Task.await(Task.async(fn -> ServerTrace.adopt(test.pid) && ServerTrace.tracing?() end))
    # A dead process leads nowhere.
    assert Task.await(Task.async(fn -> ServerTrace.adopt(task) end)) == nil
    Agent.stop(owner)
    finish(test, [passed()], :shutdown)
  end

  test "a process outliving its test, and one reused by the next test", %{browser: browser, server: server} do
    test = fake_test(%{trace: :on})
    test_pid = self()

    # A long-lived process serving requests in turn, as a keep-alive connection.
    server_process =
      spawn(fn ->
        server_loop = fn server_loop ->
          receive do
            {:serve, owner, text} ->
              if owner, do: ServerTrace.adopt(owner), else: ServerTrace.forget()
              Logger.info(text)
              send(test_pid, {:served, ServerTrace.tracing?()})
              server_loop.(server_loop)
          end
        end

        server_loop.(server_loop)
      end)

    test.run.(fn -> new_page(browser, test.pid, server) end)
    send(server_process, {:serve, test.pid, "first"})
    assert_receive {:served, true}
    send(server_process, {:serve, nil, "second, after forget"})
    assert_receive {:served, false}
    send(server_process, {:serve, test.pid, "third"})
    assert_receive {:served, true}
    finish(test, [passed()], :shutdown)

    # Its test ended: the process belongs to no test.
    send(server_process, {:serve, nil, "after the test"})
    assert_receive {:served, false}
    assert :ets.match(Results.table(), {{:adopted, server_process}, :_, :_}) == []
    Process.exit(server_process, :kill)

    texts = for %{"type" => "stdout", "text" => text} <- test_trace(test), do: text
    assert [first, third] = texts
    assert first =~ "first" and third =~ "third"
  end

  test "a process adopted for the next test drops the spans it left open for the last one" do
    sorting = fake_test(%{trace: :on})
    feast = fake_test(%{trace: :on})
    for test <- [sorting, feast], do: test.run.(fn -> :ok end)

    Task.await(
      Task.async(fn ->
        ServerTrace.adopt(sorting.pid)
        left_open = ServerTrace.start_span()
        # The same test again keeps it: its next span nests under it.
        ServerTrace.adopt(sorting.pid)
        nested = ServerTrace.start_span()
        ServerTrace.stop_span(nested, "nested")
        ServerTrace.adopt(feast.pid)
        span = ServerTrace.start_span()
        ServerTrace.stop_span(span, "feast")
        ServerTrace.stop_span(left_open, "left open")
      end)
    )

    finish(sorting, [passed()], :shutdown)
    finish(feast, [passed()], :shutdown)
    titles = fn test -> for %{"type" => "before", "callId" => "server@" <> _} = e <- test_trace(test), do: e end
    assert [nested] = titles.(sorting)
    assert nested["title"] == "nested" and nested["parentId"]
    assert [%{"title" => "feast"} = feast_span] = titles.(feast)
    refute feast_span["parentId"]
  end

  test "a Task of an adopted process belongs to its test until it adopts another or forgets" do
    traced = fake_test(%{trace: :on})
    untraced = fake_test(%{trace: :off})
    for test <- [traced, untraced], do: test.run.(fn -> :ok end)
    test_pid = self()

    Task.await(
      Task.async(fn ->
        ServerTrace.adopt(traced.pid)

        Task.await(
          Task.async(fn ->
            send(test_pid, {:fresh, ServerTrace.tracing?()})
            Logger.info("Hedwig delivers")
            # Rejected: a test that doesn't trace. Not the caller's test either.
            assert ServerTrace.adopt(untraced.pid) == nil
            send(test_pid, {:rejected, ServerTrace.tracing?()})
            Logger.info("Errol crashes")
            ServerTrace.stop_span(ServerTrace.start_span(), "Errol's delivery")
            # Nor are the processes it starts.
            Task.await(Task.async(fn -> send(test_pid, {:grandchild, ServerTrace.tracing?()}) end))
          end)
        )

        Task.await(
          Task.async(fn ->
            ServerTrace.forget()
            send(test_pid, {:forgotten, ServerTrace.tracing?()})
            Logger.info("Pigwidgeon gets lost")
          end)
        )
      end)
    )

    assert_receive {:fresh, true}
    assert_receive {:rejected, false}
    assert_receive {:grandchild, false}
    assert_receive {:forgotten, false}
    finish(traced, [passed()], :shutdown)
    finish(untraced, [passed()], :shutdown)
    # The detached Tasks' rows end with the test they detached from.
    assert :ets.match(Results.table(), {{:adopted, :_}, :detached, :_}) == []
    events = test_trace(traced)
    texts = for %{"type" => "stdout", "text" => text} <- events, do: text
    assert [hedwig] = texts
    assert hedwig =~ "Hedwig delivers"
    refute Enum.any?(events, &(&1["title"] == "Errol's delivery"))
  end

  test "capture_log still captures an adopted process's lines" do
    test = fake_test(%{trace: :on})

    captured =
      capture_log(fn ->
        test.run.(fn -> :ok end)
        ServerTrace.adopt(test.pid)
        Logger.info("Mischief managed")
        ServerTrace.forget()
      end)

    assert captured =~ "Mischief managed"
    # The test has no context, so its trace only has its own events.
    finish(test, [passed()], :shutdown)
    assert Enum.any?(test_trace(test), &(&1["type"] == "stdout" and &1["text"] =~ "Mischief managed"))
  end
end
