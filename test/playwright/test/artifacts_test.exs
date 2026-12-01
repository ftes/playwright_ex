defmodule Playwright.Test.ArtifactsTest do
  # The recording of a registered test, on fake tests: a process of its own registered as
  # `use Playwright.Test`'s setup does (`__register__/1`), whose contexts are made in processes
  # with it in `$callers`, and whose end (`__finish__/2`, its `on_exit`) runs here.
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Playwright.APIRequestContext
  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.BrowserType
  alias Playwright.Client.ClientInstrumentation
  alias Playwright.Expect
  alias Playwright.Page
  alias Playwright.Runtime.Conn
  alias Playwright.Test.BrowserPool
  alias Playwright.Test.ErrorContext
  alias Playwright.Test.Pool
  alias Playwright.Test.Recorder
  alias Playwright.Test.Results
  alias Playwright.TestBrowser
  alias Playwright.Tracing
  alias Playwright.VideoPlayer

  import Playwright.Runtime.Heap, only: [get: 2, put: 3]

  require Playwright.Test

  # How long to wait for another process's message: past ExUnit's 100 ms default, which a
  # loaded machine can exceed (the fake test's registration and exit, a listener's event).
  @wait 10_000

  setup_all do
    %{browser: BrowserPool.browser()}
  end

  defp trace(dir, handle), do: Playwright.Utils.parse_trace_raw(Path.join(dir, "trace.zip"), handle)

  defp traced?(trace, text), do: Enum.any?(trace.events, &(JSON.encode!(&1) =~ text))

  defp page(context, marker) do
    page = BrowserContext.new_page!(context)
    Page.set_content!(page, "<h1>#{marker}</h1>")
    page
  end

  # A registered test with `tags` (the modes), in a process of its own, which ends when sent
  # `{:end, messages, reason}`: `messages` of its pid (`&{:passed, &1}`), then exit `reason`.
  # Its `run.(fun)` runs `fun` in a process with it in `$callers`.
  defp fake_test(tags, marked? \\ true) do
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
            "playwright.test": if(marked?, do: :marked)
          })

        send(parent, {:registered, Playwright.Test.__register__(context)})

        receive do
          {:end, messages, reason} ->
            for message <- messages, do: Results.notify(message.(self()))
            exit(reason)
        end
      end)

    assert_receive {:registered, test}, @wait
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

    %{pid: pid, dir: test.output_dir, tmp: test.tmp, run: run}
  end

  # Ends the fake test, then runs its `on_exit`: what it printed.
  defp finish(test, messages, reason, budget \\ 10_000) do
    ref = Process.monitor(test.pid)
    send(test.pid, {:end, messages, reason})
    assert_receive {:DOWN, ^ref, :process, _, _}, @wait
    capture_io(fn -> Playwright.Test.__finish__(test.pid, budget) end)
  end

  defp passed, do: &{:passed, &1}
  defp failed, do: &{:failed, &1, {:error, %RuntimeError{message: "on purpose"}, []}}

  @tag :tmp_dir
  test "records every context of the test, and no other", %{browser: browser, tmp_dir: own_videos} do
    test = fake_test(%{trace: :on, screenshot: :on, video: :on})
    test_pid = self()

    # Another test's context: a process that is not the test's.
    spawn(fn ->
      context = Browser.new_context!(browser)
      page(context, "OTHER")
      send(test_pid, {:other, context})
    end)

    test.run.(fn ->
      alice = Browser.new_context!(browser)
      bob = Browser.new_context!(browser, record_video: %{dir: own_videos})
      page(alice, "ALICE")
      page(bob, "BOB")

      Task.async(fn ->
        context = Browser.new_context!(browser)
        page(context, "TASK")
        BrowserContext.close!(context)
        context = Browser.new_context!(browser)
        page(context, "TASK-NEW")
        BrowserContext.close!(context)
      end)
      |> Task.await()
    end)

    assert_receive {:other, other}, @wait
    BrowserContext.close!(other)
    finish(test, [passed()], :shutdown)

    files = File.ls!(test.dir)
    assert Enum.sort(Enum.filter(files, &(&1 =~ ~r/\.webm$/))) == ~w(video-1.webm video-2.webm video-3.webm video.webm)
    # The pages of the contexts closed in the body (taken at their close; no body end here).
    assert Enum.sort(Enum.filter(files, &(&1 =~ ~r/\.png$/))) == for(n <- 1..4, do: "test-finished-#{n}.png")
    assert [_] = File.ls!(own_videos)

    trace = trace(test.dir, browser)
    # A chunk per context and one per context's `request`.
    assert trace.resources |> Map.keys() |> Enum.count(&(&1 =~ ~r/^\d-trace\.trace$/)) == 8

    for marker <- ~w(ALICE BOB TASK TASK-NEW), do: assert(traced?(trace, marker), "#{marker} not in the trace")
    refute traced?(trace, "OTHER")
  end

  # A page's video is read as the page opens: the test's contexts, closed past their connection's
  # cap together, have their pages freed by its end (`Playwright.Runtime.Conn.trim/2`), and every
  # video is still saved. A driver of its own, for the small cap.
  test "the videos of contexts freed before the test's end are saved" do
    name = Module.concat(__MODULE__, VideoDriver)
    start_supervised!({Playwright.Supervisor, name: name})
    playwright = Playwright.instance(name)
    ClientInstrumentation.add_listener(get(playwright, :_instrumentation), Recorder.listener())
    browser = BrowserType.launch!(TestBrowser.browser_type(playwright), headless: TestBrowser.headless())
    Conn.run(browser.conn, fn -> Process.put(:pw_max_retained_rows, 1) end)
    test = fake_test(%{video: :on})

    pages =
      test.run.(fn ->
        for marker <- ~w(ONE TWO THREE) do
          context = Browser.new_context!(browser)
          page = page(context, marker)
          BrowserContext.close!(context)
          page
        end
      end)

    assert_raise Playwright.TargetClosedError, fn -> Page.url(hd(pages)) end
    finish(test, [passed()], :shutdown)
    assert Enum.sort(File.ls!(test.dir)) == ~w(video-1.webm video-2.webm video.webm)
  end

  test "a context of another worker's browser is recorded", %{browser: browser} do
    test = fake_test(%{trace: :on})
    other = BrowserPool.browser(launch_options: [slow_mo: 1])
    assert BrowserPool.playwright(other) != BrowserPool.playwright(browser)

    test.run.(fn ->
      page(Browser.new_context!(browser), "OWN")
      page(Browser.new_context!(other), "OTHER-BROWSER")
    end)

    finish(test, [passed()], :shutdown)
    trace = trace(test.dir, browser)
    assert traced?(trace, "OWN") and traced?(trace, "OTHER-BROWSER")
  end

  test "a context closed early keeps its artifacts; the ones left are closed at the end", %{browser: browser} do
    test = fake_test(%{trace: :on})

    {early, left} =
      test.run.(fn ->
        early = Browser.new_context!(browser)
        page(early, "EARLY")
        left = Browser.new_context!(browser)
        page(left, "LEFT")
        {early, left}
      end)

    BrowserContext.close!(early)
    test_pid = self()
    BrowserContext.on(left, :close, fn _ -> send(test_pid, :closed) end)
    finish(test, [passed()], :shutdown)
    assert_received :closed
    trace = trace(test.dir, browser)
    assert traced?(trace, "EARLY") and traced?(trace, "LEFT")
  end

  test "a failing artifact step is logged and the test's result stands", %{browser: browser} do
    test = fake_test(%{trace: :on})

    log =
      capture_log(fn ->
        test.run.(fn ->
          context = Browser.new_context!(browser)
          page(context, "STOPPED")
          # The test stops the trace the recorder started: its `stop_chunk` fails.
          Tracing.stop!(BrowserContext.tracing(context))
          assert BrowserContext.close(context) == :ok
        end)
      end)

    assert log =~ "Playwright.Test could not save the trace"
    finish(test, [passed()], :shutdown)
  end

  test "finish is bounded: past its budget it logs, then closes the contexts left and stops the recorder", %{
    browser: browser
  } do
    test = fake_test(%{trace: :on})
    context = test.run.(fn -> Browser.new_context!(browser) end)
    test_pid = self()
    BrowserContext.on(context, :close, fn _ -> send(test_pid, :closed) end)
    recorder = Recorder.lookup(test.pid)
    tmp = :sys.get_state(recorder).opts.tmp

    # Its artifact work blocks on the suspended recorder past the 50 ms budget.
    :sys.suspend(recorder)

    ref = Process.monitor(recorder)
    # Not waiting for the blocked recorder (that's in the background): it returns while the
    # recorder is still suspended, which a wait for it would never do.
    log = capture_log(fn -> finish(test, [passed()], :shutdown, 50) end)
    :sys.resume(recorder)
    # The budget left when the recorder is called: 50 ms, or less under load.
    assert [_, budget] = Regex.run(~r/Playwright.Test could not finish the recording: it took over (\d+) ms/, log)
    assert String.to_integer(budget) <= 50
    assert Recorder.lookup(test.pid) == nil
    assert_receive :closed, @wait
    assert_receive {:DOWN, ^ref, :process, _, _}, @wait
    refute File.exists?(tmp)
  end

  test "a finish killed past ExUnit's timeout: the recorder stops itself", %{browser: browser} do
    test = fake_test(%{trace: :on})
    test.run.(fn -> Browser.new_context!(browser) end)
    recorder = Recorder.lookup(test.pid)
    tmp = :sys.get_state(recorder).opts.tmp
    ref = Process.monitor(recorder)
    :sys.suspend(recorder)

    finisher = spawn(fn -> finish(test, [passed()], :shutdown, :infinity) end)
    # The finish has sent its `{:finisher, pid}` and waits for the suspended recorder.
    finishing? = fn -> {:"$gen_cast", {:finisher, finisher}} in elem(Process.info(recorder, :messages), 1) end
    wait = fn wait -> if !finishing?.(), do: Process.sleep(10) && wait.(wait) end
    wait.(wait)
    Process.exit(finisher, :kill)
    :sys.resume(recorder)

    assert_receive {:DOWN, ^ref, :process, _, _}, @wait
    refute File.exists?(tmp)
  end

  @tag Playwright.Test.use(screenshot: :on)
  test "the end of the body with a recorder gone leaves the test's result as is" do
    :ets.insert(Results.table(), {{:recorder, self()}, spawn(fn -> :ok end)})
    assert Playwright.Test.__passed__() == :ok
    :ets.delete(Results.table(), {:recorder, self()})
  end

  # `didFinishTestFunction`: the open pages at the end of the body, before `on_exit` closes them;
  # then (`persistTemporary`) those of the contexts closed in the body.
  test "screenshots at the end of the body, then of the contexts closed in it", %{browser: browser} do
    test = fake_test(%{screenshot: :on})

    test.run.(fn ->
      closed = Browser.new_context!(browser)
      page(closed, "CLOSED")
      BrowserContext.close!(closed)
      page(Browser.new_context!(browser), "OPEN")
    end)

    Recorder.capture(Recorder.lookup(test.pid), false)
    finish(test, [passed()], :shutdown)
    assert Enum.sort(File.ls!(test.dir)) == ["test-finished-1.png", "test-finished-2.png"]
  end

  @tag :tmp_dir
  test "a trace keeps only its own stacks and sources while another test traces on the driver",
       %{browser: browser, tmp_dir: tmp} do
    test = fake_test(%{trace: :on})
    # The other test's calls come from a file of their own.
    other_file = Path.join(tmp, "other_calls.ex")

    File.write!(
      other_file,
      "defmodule #{inspect(__MODULE__)}.OtherCalls, do: def(visit(page), do: Playwright.Page.set_content!(page, \"x\"))"
    )

    [{other, _}] = Code.compile_file(other_file)
    source = &"src/#{:crypto.hash(:sha, &1) |> Base.encode16(case: :lower)}#{Path.extname(&1)}"
    page = test.run.(fn -> page(Browser.new_context!(browser), "OWN") end)
    test_pid = self()

    # Another test (a process that is not this test's) traces with sources meanwhile.
    spawn(fn ->
      context = Browser.new_context!(browser)
      tracing = BrowserContext.tracing(context)
      Tracing.start!(tracing, sources: true)
      other.visit(BrowserContext.new_page!(context))
      Tracing.stop!(tracing)
      BrowserContext.close!(context)
      send(test_pid, :other_done)
    end)

    assert_receive :other_done, @wait
    test.run.(fn -> Page.set_content!(page, "<h1>AFTER</h1>") end)
    finish(test, [passed()], :shutdown)

    {:ok, files} = :zip.unzip(String.to_charlist(Path.join(test.dir, "trace.zip")), [:memory])
    files = Map.new(files, fn {name, data} -> {to_string(name), data} end)
    # The context's chunk is the second of three: its `request`'s is first (disposed as the
    # context closes), `test.trace`'s last.
    %{"files" => paths, "stacks" => stacks} = JSON.decode!(files["1-trace.stacks"])
    call_ids = for %{"type" => "before", "callId" => id} <- trace(test.dir, browser).events, do: id

    # Every stack is one of the trace's actions', every frame's file is in `files`.
    assert stacks != []
    for [id, frames] <- stacks, do: assert(id in call_ids and Enum.all?(frames, &(hd(&1) < length(paths))))
    assert Enum.uniq(paths) == paths
    assert __ENV__.file in paths
    refute other_file in paths

    sources = for "src/" <> _ = name <- Map.keys(files), do: name
    assert source.(__ENV__.file) in sources
    assert sources -- Enum.map(paths, source) == []
  end

  test "the trace's options go to Tracing.start", %{browser: browser} do
    test = fake_test(%{trace: [mode: :on, snapshots: false, screenshots: false, sources: false]})
    test.run.(fn -> page(Browser.new_context!(browser), "UNSNAPSHOTTED") end)
    finish(test, [passed()], :shutdown)

    trace = trace(test.dir, browser)
    assert traced?(trace, "UNSNAPSHOTTED")
    refute Enum.any?(trace.events, &(&1["type"] in ["frame-snapshot", "screencast-frame"]))
    refute Enum.any?(Map.keys(trace.resources), &String.starts_with?(&1, "src/"))
  end

  test "the screenshot's options go to Page.screenshot", %{browser: browser} do
    test = fake_test(%{screenshot: [mode: :on, full_page: true]})

    test.run.(fn ->
      Page.set_content!(
        BrowserContext.new_page!(Browser.new_context!(browser)),
        ~s(<div style="height: 2000px">TALL</div>)
      )
    end)

    finish(test, [passed()], :shutdown)
    # The PNG's IHDR: the full page, past the 720 px viewport.
    <<_::binary-size(16), _width::32, height::32, _::binary>> = File.read!(Path.join(test.dir, "test-finished-1.png"))
    assert height > 2000
  end

  @tag skip: VideoPlayer.skip_reason()
  test "the video's size goes to record_video", %{browser: browser} do
    test = fake_test(%{video: [mode: :on, size: %{width: 320, height: 240}]})
    test.run.(fn -> page(Browser.new_context!(browser), "SMALL") end)
    finish(test, [passed()], :shutdown)
    player = VideoPlayer.new(Path.join(test.dir, "video.webm"))
    assert {player.videoWidth, player.videoHeight} == {320, 240}
  end

  test "the video's fps and show.actions go to record_video" do
    show = %{actions: %{position: "top-left"}, test: %{level: "title"}}
    test = fake_test(%{video: [mode: :on, fps: 5, show: show]})

    assert %{recordVideo: %{fps: 5, showActions: %{position: "top-left"}, dir: _}} =
             test.run.(fn -> Recorder.before_create_browser_context(%{}) end)

    finish(test, [passed()], :shutdown)
  end

  test "a tracing group a process of the test opens as the test ends leaves no row of the test", %{browser: browser} do
    test = fake_test(%{trace: :on})
    tracing = test.run.(fn -> browser |> Browser.new_context!() |> BrowserContext.tracing() end)

    # The group's step waits for the recorder (suspended) until the test has ended.
    recorder = Recorder.lookup(test.pid)
    :sys.suspend(recorder)

    group =
      Task.async(fn ->
        Process.put(:"$callers", [test.pid])
        Tracing.group!(tracing, "late")
      end)

    wait_until(fn -> match?({:current_function, {:gen, :do_call, 4}}, Process.info(group.pid, :current_function)) end)
    ref = Process.monitor(test.pid)
    send(test.pid, {:end, [passed()], :shutdown})
    assert_receive {:DOWN, ^ref, :process, _, _}, @wait
    assert Results.result(test.pid, 5000) == {:passed, []}
    :sys.resume(recorder)
    Task.await(group)

    assert :ets.match(Results.table(), {{:test_info, test.pid, :"$1"}, :_}) == []
    capture_io(fn -> Playwright.Test.__finish__(test.pid, 10_000) end)
  end

  defp wait_until(fun, attempts \\ 100) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("timed out waiting")
      true -> Process.sleep(20) && wait_until(fun, attempts - 1)
    end
  end

  # The overlay's shadow root is closed outside upstream's test mode: its calls are in the trace.
  test "the video's show.test: the test's title and its steps over each page", %{browser: browser} do
    test = fake_test(%{trace: :on, video: [mode: :on, show: %{test: %{position: "bottom"}}]})

    test.run.(fn ->
      page = page(Browser.new_context!(browser), "TITLED")

      Playwright.Test.step "outer <step>" do
        BrowserContext.new_page!(Page.context(page))
        Playwright.Test.step("inner", fn -> :ok end)
      end
    end)

    finish(test, [passed()], :shutdown)

    events = trace(test.dir, browser).events
    htmls = for %{"method" => "screencastShowOverlay", "params" => %{"html" => html}} <- events, do: html
    # Each update removes the page's overlay before (also one a process of the page listener showed).
    removed = for %{"method" => "screencastRemoveOverlay"} <- events, do: true
    assert length(removed) == length(htmls) - 2

    assert hd(htmls) =~ "bottom: 6px; left: 50%"
    overlays = for html <- htmls, do: html |> String.split(~r/<[^>]+>|\s+/, trim: true) |> Enum.join("|")

    assert [title | _] = overlays
    assert title =~ ~r/^test\/playwright\/test\/artifacts_test\.exs\|t\d+$/
    # Each step's begin and end, on each page (the second opens in the step).
    assert overlays |> Enum.map(&String.replace_prefix(&1, title, "")) |> Enum.dedup() ==
             ["", "|outer|&lt;step>", "|outer|&lt;step>|inner", "|outer|&lt;step>", ""]
  end

  # The overlays the trace's calls leave (shown, not removed), and the ids removed more than once.
  defp overlays_left(events) do
    shows = for %{"type" => "before", "method" => "screencastShowOverlay", "callId" => id} <- events, do: id
    shown = for %{"type" => "after", "callId" => id, "result" => %{"id" => overlay}} <- events, id in shows, do: overlay
    removed = for %{"method" => "screencastRemoveOverlay", "params" => %{"id" => overlay}} <- events, do: overlay
    {shown -- removed, removed -- Enum.uniq(removed)}
  end

  # A process blocked in `Promise.await/1`.
  defp awaiting?(pid) do
    case Process.info(pid, :current_stacktrace) do
      {:current_stacktrace, stack} -> Enum.any?(stack, &match?({Playwright.Runtime.Promise, :receive_loop, _, _}, &1))
      nil -> false
    end
  end

  # Upstream's updates are one chain (`lastUpdate`): each starts once the one before it is done.
  test "the video's show.test: an update waits for the one before it, also when a process waiting in between is killed",
       %{browser: browser} do
    test = fake_test(%{trace: :on, video: [mode: :on, show: %{test: %{}}]})

    test.run.(fn ->
      me = self()
      callers = [self() | Process.get(:"$callers")]
      page = page(Browser.new_context!(browser), "TITLED")

      # A listener that blocks holds the connection's dispatch: the replies to the overlay's calls wait.
      Page.on(page, :console, fn _ ->
        send(me, {:stalled, self()})

        receive do
          :release -> :ok
        end
      end)

      spawn(fn -> Page.evaluate(page, "console.log(1)") end)
      assert_receive {:stalled, listener}, @wait

      step = fn title ->
        pid =
          spawn(fn ->
            Process.put(:"$callers", callers)
            Playwright.Test.step(title, fn -> send(me, {:body, title}) end)
          end)

        wait_until(fn -> awaiting?(pid) end)
        pid
      end

      # M's update waits for the replies to its calls, W's for M's, T's for W's.
      step.("M")
      w = step.("W")
      step.("T")
      Process.exit(w, :kill)
      refute_receive {:body, _}, 200

      send(listener, :release)
      assert_receive {:body, "M"}, @wait
      assert_receive {:body, "T"}, @wait
      Playwright.Test.step("last", fn -> :ok end)
    end)

    finish(test, [passed()], :shutdown)

    assert {[_one], []} = overlays_left(trace(test.dir, browser).events)
  end

  test "the video's show.test: the updates of processes killed in a step leave the page one overlay, each removed once",
       %{browser: browser} do
    test = fake_test(%{trace: :on, video: [mode: :on, show: %{test: %{}}]})

    test.run.(fn ->
      callers = [self() | Process.get(:"$callers")]
      page = page(Browser.new_context!(browser), "TITLED")

      for i <- 1..15 do
        pid =
          spawn(fn ->
            Process.put(:"$callers", callers)
            Stream.repeatedly(fn -> Playwright.Test.step("k#{i}", fn -> Page.title!(page) end) end) |> Stream.run()
          end)

        Playwright.Test.step("s#{i}", fn -> Page.title!(page) end)
        Process.sleep(:rand.uniform(21) - 1)
        Process.exit(pid, :kill)
      end

      # After every update asked for before it.
      Playwright.Test.step("last", fn -> :ok end)
    end)

    finish(test, [passed()], :shutdown)

    assert {[_one], []} = overlays_left(trace(test.dir, browser).events)
  end

  test "the video's show.test: the updates leave no rows of the stepping process", %{browser: browser} do
    test = fake_test(%{video: [mode: :on, show: %{test: %{}}]})

    test.run.(fn ->
      page(Browser.new_context!(browser), "TITLED")
      %{table: table} = :sys.get_state(Playwright.Runtime.ProcessOwner)
      rows = fn -> :ets.select_count(table, [{{{self(), :_}, :_}, [], [true]}]) end
      before = rows.()
      for i <- 1..10, do: Playwright.Test.step("s#{i}", fn -> :ok end)
      assert rows.() == before
    end)

    finish(test, [passed()], :shutdown)
  end

  test "a failed test keeps its screenshots and gets error-context.md, with a snapshot of a page closed after it failed, and the trace hint",
       %{browser: browser} do
    test = fake_test(%{screenshot: :only_on_failure, trace: :retain_on_failure})

    [running, first, second] =
      test.run.(fn ->
        for marker <- ~w(RUNNING FIRST SECOND), do: tap(Browser.new_context!(browser), &page(&1, marker))
      end)

    # Closed while the test runs: no errors yet, as upstream.
    BrowserContext.close!(running)
    ref = Process.monitor(test.pid)
    send(test.pid, {:end, [failed()], :shutdown})
    assert_receive {:DOWN, ^ref, :process, _, _}, @wait
    BrowserContext.close!(first)
    BrowserContext.close!(second)
    output = capture_io(fn -> Playwright.Test.__finish__(test.pid, 10_000) end)

    assert Enum.sort(File.ls!(test.dir)) ==
             ~w(error-context.md test-failed-1.png test-failed-2.png test-failed-3.png trace.zip)

    error_context = File.read!(Path.join(test.dir, "error-context.md"))
    assert error_context =~ "```\nRuntimeError: on purpose\n```"
    assert error_context =~ ~s(heading "FIRST")
    refute error_context =~ "RUNNING" or error_context =~ "SECOND"
    # The trace hint waits for the end of the suite, after ExUnit's failures (`Pool.print_after_suite/1`).
    refute output =~ "show-trace"
    trace = Path.relative_to_cwd(Path.join(test.dir, "trace.zip"))

    # Taken back, so this suite's end doesn't print it.
    {mine, others} = Enum.split_with(:sys.get_state(Pool).held, &(&1 =~ trace))
    :sys.replace_state(Pool, &%{&1 | held: &1.held -- mine})
    assert [hint] = mine
    refute Enum.any?(others, &(&1 =~ trace))
    assert hint =~ ~r/^Trace of ".*": mix playwright.cli show-trace #{Regex.escape(trace)}$/
  end

  test "held trace hints print after the suite in their order, or when the pool stops before" do
    # What the pool's `terminate/2` prints: not called here, which would also remove the running
    # pool's logger handler (`Playwright.Test.ServerTrace`).
    assert capture_io(fn -> Pool.print_held(["second", "first"]) end) == "\nfirst\nsecond\n"
    assert capture_io(fn -> Pool.print_held([]) end) == ""
    # Without ExUnit's after_suite callback, nothing is held.
    assert capture_io(fn -> Pool.print_held(nil) end) == ""
    assert {:ok, _config} = :logger.get_handler_config(:playwright_test_server_trace)
  end

  # Upstream's `_takePageSnapshot` as a context closes: `testInfo.errors` has the soft ones.
  test "a context the test closes after a soft error has the page snapshot; a passing test's none",
       %{browser: browser} do
    test = fake_test(%{})

    test.run.(fn ->
      context = Browser.new_context!(browser)
      page = page(context, "SOFT")
      # A soft error without a matcher's aria snapshot: the matcher's own `new Error`.
      assert :ok = page |> Expect.soft() |> Expect.to_match_aria_snapshot(name: "a.aria.yml", path: "a.aria.yml")
      BrowserContext.close!(context)
    end)

    assert Recorder.lookup(test.pid)
    finish(test, [passed()], :shutdown)
    error_context = File.read!(Path.join(test.dir, "error-context.md"))
    assert error_context =~ "```\nRuntimeError: "
    assert error_context =~ ~s(# Page snapshot\n\n```yaml\n- heading "SOFT")

    test = fake_test(%{})
    test.run.(fn -> BrowserContext.close!(tap(Browser.new_context!(browser), &page(&1, "PASSED"))) end)
    recorder = Recorder.lookup(test.pid)
    assert %{page_snapshot: nil} = :sys.get_state(recorder)
    finish(test, [passed()], :shutdown)
    refute File.exists?(test.dir)
  end

  test "a failed test without a context gets error-context.md, with no recorder" do
    test = fake_test(%{})
    assert Recorder.lookup(test.pid) == nil
    assert finish(test, [failed()], :shutdown) == ""
    assert File.ls!(test.dir) == ["error-context.md"]
    assert File.read!(Path.join(test.dir, "error-context.md")) =~ "```\nRuntimeError: on purpose\n```"
  end

  # #209: the test's process, and the state linked to it, are gone when its contexts close.
  test "the test's listeners run in its on_exit, not while its contexts close at its end", %{browser: browser} do
    test = fake_test(%{})
    parent = self()
    # The test's state (an `Agent.start_link/1` of it, a `start_supervised!/1` child).
    {:ok, agent} = Agent.start(fn -> 0 end)

    listener = fn event ->
      send(parent, {:listener, event})
      Agent.update(agent, &(&1 + 1))
    end

    page =
      test.run.(fn ->
        page = BrowserContext.new_page!(Browser.new_context!(browser))
        Page.on(page, :console, fn _ -> listener.(:console) end)
        Page.on(page, :close, fn _ -> listener.(:close) end)
        page
      end)

    ref = Process.monitor(test.pid)
    send(test.pid, {:end, [passed()], :shutdown})
    assert_receive {:DOWN, ^ref, :process, _, _}, @wait

    # An `on_exit` callback (a process without the test in `$callers`): the test's listener runs,
    # as does one the callback registers when the context closes.
    Page.evaluate!(page, "() => console.log('in on_exit')")
    assert_receive {:listener, :console}, @wait
    Page.on(page, :close, fn _ -> send(parent, :on_exit_listener) end)
    Agent.stop(agent)

    log =
      capture_log(fn ->
        capture_io(fn -> Playwright.Test.__finish__(test.pid, 10_000) end)
        assert_receive :on_exit_listener, @wait
        refute_receive {:listener, :close}, 200
      end)

    refute log =~ "Uncaught in event listener"
  end

  test "a passed test keeps nothing of the on_failure modes", %{browser: browser} do
    test = fake_test(%{trace: :retain_on_failure, screenshot: :only_on_failure, video: :retain_on_failure})
    test.run.(fn -> page(Browser.new_context!(browser), "PASSED") end)
    assert finish(test, [passed()], :shutdown) == ""
    refute File.exists?(test.dir)
  end

  # Upstream's `maybeGenerateNextTraceRecordingPath`: once the test ended and passed, a context's
  # chunk under `retain_on_failure` is discarded by the driver, not zipped and deleted.
  test "a passed test's chunks under retain_on_failure are discarded, not zipped, once it ended", %{browser: browser} do
    test = fake_test(%{trace: :retain_on_failure})
    zips = record_zips(browser, test.tmp)
    early = test.run.(fn -> Browser.new_context!(browser) end)
    test.run.(fn -> page(Browser.new_context!(browser), "LATE") end)
    # Closed while the test runs: zipped, as upstream (its result is not known yet).
    test.run.(fn -> BrowserContext.close!(early) end)
    assert length(zips.()) == 2
    # The one left, closed at the end: discarded.
    finish(test, [passed()], :shutdown)
    assert length(zips.()) == 2
    refute File.exists?(test.dir)
  end

  test "a failed test's chunks under retain_on_failure are zipped and kept", %{browser: browser} do
    test = fake_test(%{trace: :retain_on_failure})
    zips = record_zips(browser, test.tmp)
    test.run.(fn -> page(Browser.new_context!(browser), "FAILED") end)
    finish(test, [failed()], :shutdown)
    # The context's chunk and its `request`'s.
    assert length(zips.()) == 2
    assert traced?(trace(test.dir, browser), "FAILED")
  end

  # Upstream's `_startTraceChunkOnContextCreation` and `_stopTracing` run as internal calls: no
  # stacks sent, no actions in the trace.
  test "the recording's tracing calls are internal", %{browser: browser} do
    test = fake_test(%{trace: :on})
    methods = ~w(tracingStart tracingStartChunk tracingStopChunk addStackToTracingNoReply)
    sent = record_sent(browser, &(to_string(&1.method) in methods))
    context = test.run.(fn -> Browser.new_context!(browser) end)
    guids = [BrowserContext.tracing(context).guid, APIRequestContext.tracing(BrowserContext.request(context)).guid]
    finish(test, [passed()], :shutdown)

    {tracing, stacks} = Enum.split_with(sent.(), &(&1.guid in guids))
    # `start` (tracingStart, tracingStartChunk) and `stopChunk` of the context and its `request`.
    assert length(tracing) == 6
    assert Enum.all?(tracing, & &1.metadata.internal)
    ids = Enum.map(tracing, & &1.id)
    refute Enum.any?(stacks, &(&1.params.callData.id in ids))
  end

  # Upstream's screenshot recorder and `_takePageSnapshot` run as internal calls too.
  test "the end-of-body screenshot is internal: no stack, no action in the trace", %{browser: browser} do
    test = fake_test(%{trace: :on, screenshot: :on})
    sent = record_sent(browser, &(to_string(&1.method) in ~w(screenshot addStackToTracingNoReply)))
    page = test.run.(fn -> page(Browser.new_context!(browser), "SHOT") end)
    finish(test, [passed()], :shutdown)

    assert [screenshot] = Enum.filter(sent.(), &(&1.guid == page.guid))
    assert screenshot.metadata.internal

    refute Enum.any?(
             sent.(),
             &(to_string(&1.method) == "addStackToTracingNoReply" and &1.params.callData.id == screenshot.id)
           )

    assert File.exists?(Path.join(test.dir, "test-finished-1.png"))
    refute Enum.any?(trace(test.dir, browser).events, &(&1["type"] == "before" and &1["method"] == "screenshot"))
  end

  # The `localUtils.zip` calls of chunks under `tmp` (the test's), on the shared connection.
  defp record_zips(browser, tmp),
    do: record_sent(browser, &(to_string(&1.method) == "zip" and String.starts_with?(&1.params.zipFile, tmp)))

  # The messages `filter` keeps, sent on the shared connection while the test runs.
  defp record_sent(browser, filter) do
    connection = get(BrowserPool.playwright(browser), :_connection)
    onmessage = get(connection, :onmessage)
    {:ok, sent} = Agent.start_link(fn -> [] end)

    put(connection, :onmessage, fn message ->
      if filter.(message), do: Agent.update(sent, &[message | &1])
      onmessage.(message)
    end)

    on_exit(fn -> put(connection, :onmessage, onmessage) end)
    fn -> Agent.get(sent, &Enum.reverse/1) end
  end

  test "a test of another macro (a doctest) keeps them, as a failure's, without error-context.md", %{browser: browser} do
    test = fake_test(%{trace: :retain_on_failure, screenshot: :only_on_failure, video: :retain_on_failure}, false)
    test.run.(fn -> page(Browser.new_context!(browser), "UNKNOWN") end)
    finish(test, [], :shutdown)
    assert Enum.sort(File.ls!(test.dir)) == ~w(test-failed-1.png trace.zip video.webm)
  end

  test "the artifacts are the test's attachments, in info/1, a trace's attach steps in it", %{browser: browser} do
    test = fake_test(%{trace: :on, screenshot: :on, video: :on})

    test.run.(fn ->
      context = Browser.new_context!(browser)
      page(context, "CLOSED")
      BrowserContext.close!(context)
      page(Browser.new_context!(browser), "OPEN")
      Playwright.Test.attach("note", body: "hello")
    end)

    finish(test, [failed()], :shutdown)
    attachments = Playwright.Test.info(test.pid).attachments
    file = &Path.join(test.dir, &1)

    assert attachments == [
             %{name: "note", content_type: "text/plain", path: nil, body: "hello"},
             %{name: "screenshot", content_type: "image/png", path: file.("test-failed-1.png"), body: nil},
             %{name: "video", content_type: "video/webm", path: file.("video.webm"), body: nil},
             %{name: "video", content_type: "video/webm", path: file.("video-1.webm"), body: nil},
             %{name: "screenshot", content_type: "image/png", path: file.("test-failed-2.png"), body: nil},
             %{name: "error-context", content_type: "text/markdown", path: file.("error-context.md"), body: nil},
             %{name: "trace", content_type: "application/zip", path: file.("trace.zip"), body: nil}
           ]

    {:ok, files} = :zip.unzip(String.to_charlist(file.("trace.zip")), [:memory])
    trace = for {~c"test.trace", data} <- files, line <- String.split(data, "\n"), do: JSON.decode!(line)
    titles = for %{"type" => "before", "method" => "test.attach"} = event <- trace, do: event["title"]
    expected = ~w(note screenshot video video screenshot error-context)
    assert titles == Enum.map(expected, &~s(Attach "#{&1}"))
  end

  @tag :tmp_dir
  test "error-context.md has the errors, the source, and the page snapshot unless a matcher has one", %{tmp_dir: dir} do
    test = %{
      test_pid: self(),
      step_id_prefix: "t",
      output_dir: dir,
      title_path: ["x_test.exs", "t"],
      location: {__ENV__.file, 1}
    }

    page_snapshot = ~s(- heading "PAGE")

    stack = [{__MODULE__, :t, 1, file: __ENV__.file, line: __ENV__.line}]
    failure = {:error, %ExUnit.AssertionError{message: "on purpose"}, stack}

    read = fn -> File.read!(Path.join(dir, "error-context.md")) end

    ErrorContext.write(test, [failure], page_snapshot)

    assert read.() =~
             "# Test info\n\n- Name: x_test.exs >> t\n- Location: test/playwright/test/artifacts_test.exs:1\n"

    assert read.() =~ "```\nExUnit.AssertionError: on purpose\n```"
    assert read.() =~ ~s(# Page snapshot\n\n```yaml\n- heading "PAGE"\n```)
    assert read.() =~ ~r/^> \d+ \| +stack = .*\n +\| +\^ ExUnit.AssertionError: on purpose$/m

    matcher = %Playwright.ExpectError{message: "Expected", matcherResult: %{ariaSnapshot: ~s(- heading "OWN")}}
    ErrorContext.write(test, [{:error, matcher, []}], page_snapshot)
    assert read.() =~ ~s(```\nPlaywright.ExpectError: Expected\n```\n\n```yaml\n- heading "OWN"\n```)
    refute read.() =~ "# Page snapshot"
  end

  test "a test's dir is not emptied: a rerun keeps the first run's other files", %{browser: browser} do
    test = fake_test(%{trace: :on})
    File.mkdir_p!(test.dir)
    File.write!(Path.join(test.dir, "test-failed-2.png"), "first run")
    test.run.(fn -> page(Browser.new_context!(browser), "RERUN") end)
    finish(test, [passed()], :shutdown)
    assert Enum.sort(File.ls!(test.dir)) == ["test-failed-2.png", "trace.zip"]
  end
end

defmodule Playwright.Test.ArtifactsTest.TagsTest do
  # The modes from `Playwright.Test.use/1` in tags, over the config: a test's `@tag` over its
  # `@describetag` over the module's `@moduletag`.
  use ExUnit.Case, async: true
  use Playwright.Test

  alias Playwright.Test.Recorder

  @moduletag Playwright.Test.use(video: :on, screenshot: [mode: :only_on_failure, full_page: true])

  defp modes, do: Map.take(Recorder.registration(self()), [:trace, :screenshot, :video])

  test "the module's tags; the config for the rest" do
    assert modes() == %{
             trace: [mode: :off, snapshots: true, screenshots: true, sources: true, attachments: true],
             screenshot: [mode: :only_on_failure, full_page: true],
             video: [mode: :on]
           }
  end

  describe "a describe block" do
    @describetag Playwright.Test.use(video: :off, trace: :on)

    # Kept on failure only, so the passing test leaves no files.
    @tag Playwright.Test.use(trace: :retain_on_failure)
    test "the test's over the describe's over the module's" do
      assert %{trace: [mode: :retain_on_failure] ++ _, video: [mode: :off], screenshot: [mode: :only_on_failure] ++ _} =
               modes()
    end
  end
end

defmodule Playwright.Test.ArtifactsTest.UseOptionsCase do
  # A template forwarding its options as is (ExUnit's too), after its own defaults.
  use ExUnit.CaseTemplate
  use Playwright.Test

  using opts do
    quote do
      use Playwright.Test, trace: :retain_on_failure, screenshot: :only_on_failure, video: :on
      use Playwright.Test, unquote(opts)
    end
  end
end

defmodule Playwright.Test.ArtifactsTest.UseOptionsTest do
  # The modes from `use Playwright.Test`'s options (upstream's `test.use({ trace: 'on' })`): over
  # the config, under the tags.
  use ExUnit.Case, async: true
  use Playwright.Test, trace: :retain_on_failure, screenshot: :only_on_failure, video: :on

  alias Playwright.Test.Recorder

  @moduletag Playwright.Test.use(screenshot: [mode: :only_on_failure, full_page: true])

  @trace_defaults [snapshots: true, screenshots: true, sources: true, attachments: true]

  def modes, do: Map.take(Recorder.registration(self()), [:trace, :screenshot, :video])

  test "the use options over the config, the module's tags over them" do
    assert modes() == %{
             trace: [mode: :retain_on_failure] ++ @trace_defaults,
             screenshot: [mode: :only_on_failure, full_page: true],
             video: [mode: :on]
           }
  end

  @tag Playwright.Test.use(video: :off)
  test "the test's tag over them" do
    assert %{trace: [mode: :retain_on_failure] ++ _, video: [mode: :off]} = modes()
  end

  defp compile(opts) do
    Code.compile_string("""
    defmodule Playwright.Test.ArtifactsTest.UseOptionsTest.Invalid do
      use ExUnit.Case
      use Playwright.Test, #{opts}
    end
    """)
  end

  test "an unknown option raises at compile time; a duplicated one's later wins" do
    assert_raise ArgumentError, ~r/use Playwright.Test: unknown option slow_mo, /, fn ->
      compile("slow_mo: 1")
    end

    assert_raise ArgumentError, ~r/unknown option video.full_page, /, fn ->
      compile("video: [mode: :on, full_page: true]")
    end

    assert [{:mode, :off} | _] = Playwright.Test.Options.use_options(trace: :on, trace: :off).trace
  end

  test "a typo through a case template raises at compile time" do
    assert_raise ArgumentError, ~r/use Playwright.Test.*: unknown option screnshot, /, fn ->
      Code.compile_string("""
      defmodule Playwright.Test.ArtifactsTest.UseOptionsTest.Typo do
        use Playwright.Test.ArtifactsTest.UseOptionsCase, async: true, screnshot: :on
      end
      """)
    end
  end

  test "a use in a case template's body takes no options" do
    assert_raise CompileError,
                 ~r/use Playwright.Test in a case template's body takes no options, got: \[trace: :on\]; put them in the template's `using` block/,
                 fn ->
                   Code.compile_string("""
                   defmodule Playwright.Test.ArtifactsTest.UseOptionsTest.BodyCase do
                     use ExUnit.CaseTemplate
                     use Playwright.Test, async: true, trace: :on
                   end
                   """)
                 end
  end
end

defmodule Playwright.Test.ArtifactsTest.UseTagsOffTest do
  # Tags named as the options set no mode: a `@tag :screenshot` is only a label.
  use ExUnit.Case, async: true
  use Playwright.Test, trace: :retain_on_failure

  import Playwright.Test.ArtifactsTest.UseOptionsTest, only: [modes: 0]

  @moduletag :screenshot

  @tag trace: :on, video: true
  test "the use options and the config, not the tags", ctx do
    assert %{trace: [mode: :retain_on_failure] ++ _, screenshot: [mode: :off], video: [mode: :off]} = modes()
    assert %{screenshot: true, trace: :on, video: true} = ctx
  end
end

defmodule Playwright.Test.ArtifactsTest.UseTemplateTest do
  # The module's `use`s merge per key, the later winning; ExUnit's options go to ExUnit.Case.
  use Playwright.Test.ArtifactsTest.UseOptionsCase, async: true, video: :off, screenshot: :on
  use Playwright.Test, screenshot: :off

  import Playwright.Test.ArtifactsTest.UseOptionsTest, only: [modes: 0]

  test "the module's uses merged, the template's defaults under them", ctx do
    assert ctx.async
    assert %{trace: [mode: :retain_on_failure] ++ _, screenshot: [mode: :off], video: [mode: :off]} = modes()
  end
end

defmodule Playwright.Test.ArtifactsTest.UseAttributeTest do
  # Options that are an expression, evaluated in the module's body.
  @opts [async: true, video: :off]
  use Playwright.Test.ArtifactsTest.UseOptionsCase, @opts

  import Playwright.Test.ArtifactsTest.UseOptionsTest, only: [modes: 0]

  test "a module attribute as the options", ctx do
    assert ctx.async

    assert %{trace: [mode: :retain_on_failure] ++ _, screenshot: [mode: :only_on_failure], video: [mode: :off]} =
             modes()
  end
end

defmodule Playwright.Test.ArtifactsTest.UseCaseTest do
  # `Playwright.Case` forwards the options.
  use Playwright.Case, async: true, trace: :retain_on_failure

  import Playwright.Test.ArtifactsTest.UseOptionsTest, only: [modes: 0]

  test "the options of use Playwright.Case", %{page: page} do
    assert %Page{} = page
    assert %{trace: [mode: :retain_on_failure] ++ _, video: [mode: :off]} = modes()
  end
end
