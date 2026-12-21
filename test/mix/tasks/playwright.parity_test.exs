defmodule Mix.Tasks.Playwright.ParityTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Playwright.Parity

  test "ts_members/1: class methods and top-level functions, in order" do
    source = """
    export class Browser extends ChannelOwner<channels.BrowserChannel> implements api.Browser {
      readonly _contexts = new Set<BrowserContext>();
      private _isConnected = true;
      static from(browser: channels.BrowserChannel): Browser {
        return (browser as any)._object;
      }
      async newContext(options: BrowserContextOptions = {}): Promise<BrowserContext> {
        if (x) {
          foo();
        }
      }
      private _didCreateContext(context: BrowserContext) {}
      get _name(): string {}
      waitForEvent<T>(event: string): Promise<T>;
      async [Symbol.asyncDispose]() {}
    }

    interface Transport {
      send(message: string): void;
    }

    export function isTargetClosedError(error: Error) {}
    function checkListener(listener: any) {}
    """

    assert Parity.ts_members(source) == [
             {"Browser", "from"},
             {"Browser", "newContext"},
             {"Browser", "_didCreateContext"},
             {"Browser", "_name"},
             {"Browser", "waitForEvent"},
             {nil, "isTargetClosedError"},
             {nil, "checkListener"}
           ]
  end

  test "ts_members/1: statements of top-level functions are no members" do
    source = """
    export class TestTracing {
      private _shouldCaptureTrace() {
        if (this._options?.mode === 'on')
          return true;
      }
    }

    function generatePreview(value: any, visited = new Set<any>()): string {
      if (visited.has(value))
        return '';
      for (const v of value) {}
    }
    """

    assert Parity.ts_members(source) == [{"TestTracing", "_shouldCaptureTrace"}, {nil, "generatePreview"}]
  end

  @tag :tmp_dir
  test "check_constants/2: a constant copied from upstream equals upstream's", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "ours.ex"), "  @version 10\n  @schema 3\n")
    File.write!(Path.join(dir, "theirs.ts"), "const version: trace.VERSION = 11;\nconst schema = 3;\n")
    version = {"version", {Path.join(dir, "ours.ex"), ~r/^  @version (\d+)$/m}, {"theirs.ts", ~r/VERSION = (\d+);/}}
    schema = {"schema", {Path.join(dir, "ours.ex"), ~r/^  @schema (\d+)$/m}, {"theirs.ts", ~r/schema = (\d+);/}}
    gone = {"gone", {Path.join(dir, "ours.ex"), ~r/^  @schema (\d+)$/m}, {"theirs.ts", ~r/gone = (\d+);/}}

    assert Parity.check_constants(dir, [version, schema, gone]) == [
             ~s(version: "10" here, "11" in theirs.ts upstream: port the change),
             "gone: not found in theirs.ts upstream, update @upstream_constants"
           ]

    File.write!(Path.join(dir, "theirs.ts"), "const schema = 3;\nconst schema = 4;\n")

    assert Parity.check_constants(dir, [schema]) == [
             "schema: multiple matches in theirs.ts upstream, update @upstream_constants"
           ]
  end

  test "root_module/2: the only declaring module, else the one named after the file" do
    mod = &%{name: &1, declares_upstream: &2}
    request = mod.(Playwright.Client.Request, true)
    network = mod.(Playwright.Client.Network, true)
    root = mod.(Playwright.Client.Connection.Root, false)
    connection = mod.(Playwright.Client.Connection, true)
    keyboard = mod.(Playwright.Client.Keyboard, true)
    mouse = mod.(Playwright.Client.Mouse, true)

    assert Parity.root_module("src/client/network.ts", [request, network]) == network
    assert Parity.root_module("src/client/connection.ts", [root, connection]) == connection
    assert Parity.root_module("src/client/input.ts", [keyboard, mouse]) == nil
  end

  test "spec_tests/1: static names, flattened, dynamic ones skipped" do
    source = ~S"""
    it('should work', async ({ page }) => {});
    it.describe('nested', () => {
      test.fixme("should handle \"quotes\"", async () => {});
      it(`should be a template`, async () => {});
      it(`should be ${dynamic}`, async () => {});
      it('should be ' + name, async () => {});
      test.describe.configure({ mode: 'serial' });
      test.step('not a test', async () => {});
    });
    browserTest('should work', async ({ browser }) => {});
    """

    assert Parity.spec_tests(source) == [
             "should work",
             ~s(should handle "quotes"),
             "should be a template",
             "should work"
           ]
  end

  test "spec_ids/1: the identifiers of static, template and concatenated names" do
    source = ~S"""
    it('AA-001 should work', async ({ page }) => {});
    it(`AA-002 should be ${dynamic}`, async () => {});
    it('AA-003 wpt #' + range, async () => {});
    it('no identifier', async () => {});
    test.step('AA-004 not a test');
    """

    assert Parity.spec_ids(source) == MapSet.new(~w(AA-001 AA-002 AA-003))
  end

  test "unordered/2: names outside the longest common subsequence, unknown names ignored" do
    assert Parity.unordered(~w(a b c d e), ~w(a d b x c e)) == ["d"]
    assert Parity.unordered(~w(a b c d), ~w(b c d a)) == ["a"]
    assert Parity.unordered(~w(a b), ~w(a b)) == []
  end

  @tag :tmp_dir
  test "ported_in_order/1: functions and module-level marker names, in file order", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "page.ex")

    File.write!(file, """
    defmodule Page do
      def b(this), do: this

      # a, c  -- not ported: reason
      def d(this) do
        # e  -- not ported: inside a body
        this
      end

      defp b(this, _), do: this

      defmodule Nested do
        # f  -- ported as g/1
        def g(this), do: this
      end
    end
    """)

    [page, nested] = Parity.elixir_modules(file)
    assert Parity.ported_in_order(page) == ~w(b a c d b)
    assert Parity.ported_in_order(nested) == ~w(f g)
  end

  test "skip_reasons/1: static reasons of skip tags, with their lines" do
    source = ~S"""
    defmodule T do
      @no_server "not ported: TestServer.close"
      @moduletag skip: if(@browser_name == "webkit", do: "upstream skip: webkit")

      @tag skip: "not ported: Page.emulateMedia"
      test "a"

      describe "nested" do
        @tag :page
        @tag skip:
               "not ported: Page.pdf " <>
                 "(chromium only)"
        test "b"
      end

      @tag skip: (case @browser_name do
                    "firefox" -> "not ported: Worker.waitForEvent"
                    _ -> false
                  end)
      test "c"

      @tag skip: @no_server
      test "d"

      @tag skip: System.get_env("SKIP")
      test "e"
    end
    """

    assert Parity.skip_reasons(source) == [
             {3, "upstream skip: webkit"},
             {5, "not ported: Page.emulateMedia"},
             {10, "not ported: Page.pdf (chromium only)"},
             {16, "not ported: Worker.waitForEvent"},
             {22, "not ported: TestServer.close"}
           ]
  end

  test "conditional_annotation?/2 and upstream_test_bodies/2: conditions that vary between our runs" do
    source = """
    it('a', async ({ browserName }) => {
      it.skip(browserName !== 'webkit', 'webkit only');
      it.fail(browserName === 'chromium');
    });
    it('b', async ({ headless, browserName }) => {
      it.skip(browserName !== 'webkit' || headless, 'headed webkit');
      it.fixme(true, 'always');
      it.fail(mode !== 'default');
    });
    """

    [a] = Parity.upstream_test_bodies(source, "a")
    [b] = Parity.upstream_test_bodies(source, "b")
    assert Parity.upstream_test_bodies(source, "c") == []
    assert String.contains?(a, "webkit only") and not String.contains?(a, "headed webkit")
    assert Parity.conditional_annotation?(a, "skip")
    assert Parity.conditional_annotation?(a, "fail")
    refute Parity.conditional_annotation?(a, "fixme")
    refute Parity.conditional_annotation?(b, "skip")
    refute Parity.conditional_annotation?(b, "fixme")
    refute Parity.conditional_annotation?(b, "fail")
  end

  @tag :tmp_dir
  test "removed literals follow the test ID through a rename, even when another test keeps them", %{tmp_dir: dir} do
    old = Path.join(dir, "old")
    spec = "tests/library/grid.spec.ts"
    file = Path.join(dir, "grid_test.exs")
    File.mkdir_p!(Path.dirname(Path.join(old, spec)))
    File.mkdir_p!(Path.dirname(Path.join(dir, spec)))

    previous = """
    test('BT-097 grid 3', async () => {
      expect(grid.output).toContain('Starting ChromeDriver');
    });
    test('BT-099 grid 4.8.3', async () => {
      expect(grid.output).toContain('Starting ChromeDriver');
      expect(
        grid.output
      ).toContain('Session created');
      await grid.waitForOutput('Deleted session');
      expect(error.message).toBe('Node error');
      expect(grid.output).toContain('still expected');
    });
    """

    current = """
    test('BT-097 grid 3', async () => {
      expect(grid.output).toContain('Starting ChromeDriver');
    });
    test('BT-099 grid 4.11.0', async () => {
      expect(grid.output).toContain('Session created by the Node');
      expect(
        grid.output
      ).toContain("still expected");
    });
    """

    mirror = """
    defmodule GridTest do
      @upstream "#{spec}"
      test "BT-097 grid 3" do
        assert output(grid) =~ "Starting ChromeDriver"
      end
      test "BT-099 grid 4.11.0", %{grid: grid} do
        assert output(grid) =~ "Starting ChromeDriver"
        assert output(grid) =~ "Session created"
        wait_for_output(grid, "Deleted session")
        # deviation: Elixir's error text.
        refute message == "Node error"
        assert other == "Local assertion"
        log("Session created")
        assert output(grid) =~ "still expected"
      end
    end
    """

    File.write!(Path.join(old, spec), previous)
    File.write!(Path.join(dir, spec), current)
    File.write!(file, mirror)
    tests = Parity.registry(dir, [file]).tests
    assert Parity.check_removed_assertions(old, old, tests) == []
    assert [first, second, third] = Parity.check_removed_assertions(old, dir, tests)
    assert first =~ ~s(#{file}:7: BT-099 still checks "Starting ChromeDriver")
    assert second =~ ~s(#{file}:8: BT-099 still checks "Session created")
    assert third =~ ~s(#{file}:9: BT-099 still checks "Deleted session")
  end

  @tag :tmp_dir
  test "slow_scopes/1 and check_slow/2: upstream slow() needs a timeout tag using @slow_timeout", %{tmp_dir: dir} do
    assert Parity.slow_scopes("test.slow();\nit('a', () => {});\n") == [:file]

    source = """
    it.describe('d', () => {
      it.beforeEach(async () => {
        it.slow();
      });
      it('a', async ({ page }) => {
        it.slow(trace === 'on');
      });
    });
    it('b', {
      annotation: { type: 'issue' },
    }, async ({ page }) => {
      it.slow(true, 'Large');
    });
    """

    assert Parity.slow_scopes(source) == [{:describe, "d"}, {:test, "b", :file}]

    File.mkdir_p!(Path.join(dir, "tests"))
    File.write!(Path.join(dir, "tests/x.spec.ts"), source)
    test = &%{name: &1, describe: &2, body?: true, slow?: &3, spec: "tests/x.spec.ts", file: "x_test.exs", line: 1}
    tests = [test.("a", "d", false), test.("a", nil, false), test.("b", nil, true), test.("c", "d", true)]

    assert Parity.check_slow(dir, tests) == [
             ~s|x_test.exs:1: "a" is `slow()` upstream: tag it `timeout: @slow_timeout`|
           ]
  end

  test "cited_members/1: Class.member names outside parentheses of a reason that only lists API names" do
    assert Parity.cited_members("not ported: Page.emulateMedia") == [{"Page", "emulateMedia"}]
    assert Parity.cited_members("not ported: Locator.evaluate (ElementHandle), expect") == [{"Locator", "evaluate"}]

    assert Parity.cited_members("not ported: waitForEvent, JSHandle.jsonValue and BrowserContext.storageState") ==
             [{"JSHandle", "jsonValue"}, {"BrowserContext", "storageState"}]

    assert Parity.cited_members("not ported: Page.removeAllListeners (behavior option)") ==
             [{"Page", "removeAllListeners"}]

    # Prose explains why a member that exists still cannot be used.
    assert Parity.cited_members("not ported: Page.removeAllListeners behavior option") == []
    assert Parity.cited_members("not ported: EventEmitter.emit with several arguments (one event argument)") == []
    # Names in parentheses are context, not citations.
    assert Parity.cited_members(
             "not ported: toImpl (server internals: Frame.nonStallingRawEvaluateInExistingMainContext)"
           ) ==
             []

    assert Parity.cited_members("not ported: utils.parsePattern (server-side)") == []
    assert Parity.cited_members("upstream fixme: Page.emulateMedia") == []
  end

  test "ported?/2: the client or the facade exports the snake_case member" do
    assert Parity.ported?("Page", "emulateMedia")
    assert Parity.ported?("APIRequestContext", "storageState")
    refute Parity.ported?("Frame", "nonStallingRawEvaluateInExistingMainContext")
    refute Parity.ported?("Promise", "then")
  end

  @tag :tmp_dir
  test "check_skips/2: a stale skip per cited member that is ported", %{tmp_dir: tmp_dir} do
    file = Path.join(tmp_dir, "page_test.exs")

    File.write!(file, ~S"""
    defmodule PageTest do
      @tag skip: "not ported: Page.emulateMedia, Page.requestGC"
      test "a"
    end
    """)

    assert Parity.check_skips([file], fn _, member -> member == "emulateMedia" end) ==
             ["stale skip: #{file}:2 cites Page.emulateMedia, which is ported"]
  end

  test "check_files/4: unclaimed files that are not excluded, and stale exclusions" do
    files = ~w(a.ts b.ts c.ts d.ts)
    claimed = MapSet.new(~w(a.ts d.ts other.ts))
    exclusions = %{"b.ts" => "type-only", "d.ts" => "ported since", "gone.ts" => "removed upstream"}

    assert Parity.check_files(files, claimed, exclusions, "no module") == [
             "c.ts: no module",
             "d.ts: excluded but has a module with `@upstream` for it, drop the exclusion",
             "gone.ts: excluded but not found upstream, drop the exclusion"
           ]

    assert Parity.check_files(~w(a.ts b.ts), claimed, %{"b.ts" => "type-only"}, "no module") == []
  end

  test "check_fixtures/3: option fixtures missing here or upstream, of another scope, defaults, stale exclusions" do
    source = """
    const playwrightFixtures = ({
      trace: ['off', { scope: 'worker', option: true, box: true }],
      browserName: [({ defaultBrowserType }, use) => use(defaultBrowserType), { scope: 'worker', option: true, box: true }],
      browser: [async ({ playwright }, use) => {
        await use(browser);
      }, { scope: 'worker', timeout: 0 }],
      locale: [({ contextOptions }, use) => use(contextOptions.locale ?? 'en-GB'), { option: true, box: true }],
      colorScheme: [({ contextOptions }, use) => use(contextOptions.colorScheme === undefined ? 'light' : contextOptions.colorScheme), { option: true, box: true }],
      viewport: [({ contextOptions }, use) => use(contextOptions.viewport === undefined ? { width: 1280, height: 720 } : contextOptions.viewport), { option: true, box: true }],
      baseURL: [async ({ }, use) => {
        await use(process.env.PLAYWRIGHT_TEST_BASE_URL);
      }, { option: true, box: true }],
      newOption: [undefined, { option: true, box: true }],
      headless: [({ launchOptions }, use) => use(launchOptions.headless ?? someDefault()), { scope: 'worker', option: true, box: true }],
      deviceScaleFactor: [({ contextOptions }, use) => use(contextOptions.deviceScaleFactor ?? DEFAULT_SCALE), { option: true, box: true }],
    });
    """

    assert Parity.ts_option_fixtures(source)["viewport"] == %{scope: :test, default: "{ width: 1280, height: 720 }"}
    assert Parity.ts_option_fixtures(source)["baseURL"] == %{scope: :test, default: nil}
    refute Map.has_key?(Parity.ts_option_fixtures(source), "browser")

    ours = %{
      scopes: %{
        "trace" => :test,
        "browserName" => :test,
        "locale" => :test,
        "colorScheme" => :test,
        "viewport" => :test,
        "baseURL" => :test,
        "gone" => :test,
        "headless" => :worker,
        "deviceScaleFactor" => :test
      },
      defaults: %{
        "locale" => "en-US",
        "colorScheme" => "light",
        "viewport" => %{width: 1280, height: 720},
        "offline" => false
      }
    }

    assert Parity.check_fixtures(source, ours, %{"trace" => "per test", "locale" => "stale"}) == [
             "browserName: worker-scoped in Playwright Test, test-scoped here (Playwright.Test.Options), or list it in @fixture_exclusions",
             "gone: an option of Playwright.Test, but no option fixture of Playwright Test's",
             "newOption: an option fixture of Playwright Test's (test-scoped) that Playwright.Test lacks, add it or list it in @fixture_exclusions",
             "locale: in @fixture_exclusions but the same here as upstream's at this pin, drop it",
             "deviceScaleFactor: Playwright Test's default `DEFAULT_SCALE` is no literal js_literal/1 parses, parse it here",
             ~s(locale: Playwright Test's default is "en-GB", @context_defaults has "en-US" \(Playwright.Test.Options\)),
             ~s(offline: Playwright Test's default is nil, @context_defaults has false \(Playwright.Test.Options\))
           ]
  end

  test "js_literal/1: the literals of upstream's defaults, :error for the rest" do
    for {source, value} <- [
          {"true", true},
          {"false", false},
          {"0", 0},
          {"-1.5", -1.5},
          {"null", nil},
          {"undefined", nil},
          {"'en-US'", "en-US"},
          {~s("en-US"), "en-US"},
          {"{ width: 1280, height: 720 }", %{width: 1280, height: 720}},
          {"{}", %{}}
        ],
        do: assert(Parity.js_literal(source) == {:ok, value})

    for source <- ["someDefault()", "DEFAULT", "{ a: 1, b: f() }", "[1, 2]", "'it\\'s'"],
        do: assert(Parity.js_literal(source) == :error)
  end

  test "check_function_params/2: unclassified params, stale entries, a registrant without Callers" do
    params = ~w[Page.route(url) Page.onX(handler) Page.waitForX(predicate) Page.onY(handler)]

    table = %{
      "Page.route(url)" => {:registrant, Playwright.Client.RouteHandler},
      "Page.waitForX(predicate)" => :caller,
      "Page.onY(handler)" => {:registrant, Playwright.Client.Mouse},
      "Page.gone(handler)" => :caller
    }

    assert Parity.check_function_params(params, table) == [
             "Page.onX(handler): function-typed, say where the client calls it in @function_params (PORTING.md, `$callers`)",
             "Page.gone(handler): in @function_params but no function-typed parameter at this pin, drop it",
             "Page.onY(handler): Playwright.Client.Mouse does not run it under `$callers` (`Runtime.Callers`)"
           ]
  end

  @tag :tmp_dir
  test "check_registry/1: tests at the pin ported, upstream-skipped or ruled out; rules that match", %{tmp_dir: dir} do
    write = fn path, content ->
      File.mkdir_p!(Path.dirname(Path.join(dir, path)))
      File.write!(Path.join(dir, path), content)
    end

    write.("up/tests/page/a.spec.ts", """
    it('AA-001 ported', async () => {});
    it('AA-002 ported and ruled out', async () => {});
    it('AA-003 bodiless', async () => {});
    it('AA-004 upstream skipped', async () => {});
    """)

    write.("up/tests/page/b.spec.ts", "it('BB-001 unmirrored', async () => {});\n")
    write.("up/tests/page/c.spec.ts", "it(`CC-001 ruled out ${'file'}`, async () => {});\n")
    write.("up/tests/page/d.spec.ts", "it('DD-001 not in the registry', async () => {});\n")

    write.("a_test.exs", """
    defmodule ATest do
      @upstream "tests/page/a.spec.ts"
      test "AA-001 ported", do: :ok
      test "AA-002 ported and ruled out", do: :ok
      test "AA-003 bodiless"
      @tag skip: "upstream fixme: x"
      test "AA-004 upstream skipped"
      test "not upstream", do: :ok
    end
    """)

    write.("registry.md", """
    | `AA-001` | `page/a.spec.ts` | ported |
    | `AA-002` | `page/a.spec.ts` | ported and ruled out |
    | `AA-003` | `page/a.spec.ts` | bodiless |
    | `AA-004` | `page/a.spec.ts` | upstream skipped |
    | `AA-005` | `page/a.spec.ts` | newer than the pin |
    | `BB-001` | `page/b.spec.ts` | unmirrored |
    | `CC-001` | `page/c.spec.ts` | ruled out file |
    """)

    write.("rules.txt", """
    AA-002    Reason.
    AA-005    Not at the pin.
    page/c    Whole file.
    """)

    registry =
      Parity.registry(
        Path.join(dir, "up"),
        [Path.join(dir, "a_test.exs")],
        Path.join(dir, "registry.md"),
        Path.join(dir, "rules.txt")
      )

    assert registry.absent == 1

    assert Parity.check_registry(registry) == [
             "AA-002 (page/a: ported and ruled out) is ported, but upstream_not_ported.txt:1 rules it out",
             "AA-003 (page/a: bodiless) is neither ported (a test with a body) nor ruled out in upstream_not_ported.txt",
             "tests/page/b.spec.ts: no test module with `@upstream` for it, and 1 of its tests (BB-001) are not " <>
               "ruled out in upstream_not_ported.txt: mirror it or rule them out",
             "tests/page/d.spec.ts: no test module with `@upstream` for it, and not in the registry: mirror it",
             "upstream_not_ported.txt:2: AA-005 matches no registry test at the pin"
           ]

    assert ["registry: 1 tests not at the pin (ignored), 1 mirrored tests not matched", "  " <> _] =
             Parity.registry_info(registry)
  end
end
