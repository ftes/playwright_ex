# Changelog for v1

1.x is a clean cut from 0.16: a statement-by-statement port of Playwright's JavaScript client,
renamed to `Playwright` and licensed under Apache-2.0 (0.x stays MIT). To move from 0.x, follow
[Upgrading from 0.x](https://hexdocs.pm/playwright_ex/upgrading-from-0-x.html).

See [Installation](README.md#installation) for the dependency and
[Versioning](README.md#versioning) for how versions follow Playwright's.
Each release names its exact driver. The format
is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [1.66.1] 2026-12-21

Drives [Playwright 1.66.1](https://github.com/microsoft/playwright/releases/tag/v1.66.1), on
Node 26.15.1. No upstream API changes.

### Fixed

- On Elixir 1.18, very large numbers in attribute selectors now parse as infinity instead
  of raising `ArgumentError`.

## [1.66.0] 2026-12-21

Drives [Playwright 1.66.1](https://github.com/microsoft/playwright/releases/tag/v1.66.1), on
Node 26.15.1.

### Breaking changes

- `Locator.wait_for_function/4` now awaits promises returned by the predicate. A promise
  that resolves to `false` keeps the wait going. A rejection fails the call.
- ARIA snapshots now include `[required]` for controls with `required` or `aria-required="true"`.
  The accessible names of `<option>` and `<optgroup>` now use their `label` attribute when
  present. Check snapshot expectations and role locators that match by name.
- ARIA snapshots with `mode: :ai` can show relative links and now include `/baseURI` on
  iframe nodes. Resolve links against the containing document's `document.baseURI`.
- `BrowserContext.add_cookies/2` now derives the default path from a `url` without the
  trailing slash: `https://example.com/api/login` gives `/api` instead of `/api/`.
  To keep the old scope for this HTTPS example, replace `url` with `domain: "example.com"`,
  `path: "/api/"` and `secure: true`. Playwright infers `secure: true` from an HTTPS URL
  only when you supply `url`.

### Added

- `locate_only_visible: true` in `Playwright.Test` or a browser context restricts locator
  matches to visible elements, including when selecting the first, last or nth match.
- `BrowserContext.new_page/2` accepts `background: true` to open a page without selecting it.
- `BrowserType.connect/3` accepts `launch_options` for servers that launch a browser per
  connection. `BrowserType.connect_over_cdp/3` accepts `extension://` and `remote-debugging://` URLs.
- `get_by_label` now finds form-associated custom elements by their associated labels.
- `Screencast.start/2` records AV1 video in Chromium when the path ends in `.mp4`.

### Fixed

- The JSON reporter marks a merged spec as failed if it failed in any project.
- Match JavaScript when capitalizing an initial Unicode character, truncating with an
  emoji suffix and quoting control characters in text selectors (#548).
- Attribute selectors use JavaScript whitespace and preserve negative zero and the
  rounding of binary, octal and hexadecimal numbers (#546).
- An empty subtitle no longer adds a trailing space to a protocol call's title.
- Match JavaScript whitespace in selector chains, split headers and MIME types.
  Empty separators no longer split headers into characters.

## [1.65.1] 2026-12-12

Drives [Playwright 1.65.2](https://github.com/microsoft/playwright/releases/tag/v1.65.2), on
Node 26.14.0. No upstream API changes.

### Added

- `Playwright.Test.add_library_apps/1`: a library built on playwright_ex marks its app's frames
  as library frames, once from its `Application.start/2`. Wherever playwright_ex leaves its own
  frames out, it leaves the library's out too: its steps (boxed or not), driver calls and
  matchers are located at the user's call, in traces, reports' error locations and GitHub
  annotations
  (deviation: upstream has no such call).

## [1.65.0] 2026-12-09

Changes since 0.16.0, gathered across the release candidates. 1.x is licensed under
Apache-2.0, as a port of Playwright's client (0.x stays MIT). To move from 0.x, follow
[Upgrading from 0.x](https://hexdocs.pm/playwright_ex/upgrading-from-0-x.html).

Drives [Playwright 1.65.2](https://github.com/microsoft/playwright/releases/tag/v1.65.2), on
Node 26.14.0.

### Added

The client:

- Playwright's whole client API, with a tuple (`:ok` for a call JS returns nothing from) and a
  bang form per awaited call: `Playwright.Promise` for calls JS starts without `await`
  (`Promise.async/1`, `all/1`, `race/1`, `any/1`), `Playwright.RegExp` for JS regexes,
  `AbortController` signals, API requests, `CDPSession`, `Clock`, `Credentials` and the rest.
- `on/3`, `once/3`, `wait_for_event` and the other event functions take any string as an
  event, as JS's emitters do (one that never fires: a wait times out); atoms raise for an
  unknown event.
- User callbacks (route handlers, listeners, exposed functions, locator handlers) run with the
  registering process's `$callers`, so the Ecto sandbox, Mox and `Req.Test` find the test.
- A warning when the connection has waited 5 s for one listener or route handler, which stalls
  every page on it: it names the listener, shows where it waits and points to the fix
  ([Concurrency](https://hexdocs.pm/playwright_ex/concurrency.html#no-blocking-work-in-listeners)).
- `Playwright.device/1` and `Playwright.devices/0`, Playwright's device descriptors as static
  data (upstream's `import { devices }`): a keyword list of options, so it works at compile time
  and spreads as upstream's `...devices['iPhone 13']` (`Playwright.device("iPhone 13") ++
  [viewport: ...]`). The driver's `Playwright.devices/1` remains, with maps.
- `mix playwright.install` (`--no-browsers` for the driver only), `mix playwright.cli` and
  `mix playwright.codegen`, which records what you do in the browser, with Playwright's
  Inspector, as a `Playwright.Case` test module or a script (codegen's options, such as
  `--device`, pass through to the driver's).

`Playwright.Test`, Playwright Test's runner for ExUnit
([Testing with ExUnit](https://hexdocs.pm/playwright_ex/testing-with-exunit.html)):

- `Playwright.Case` gives each test a `page` from a pooled worker browser
  (`Playwright.Test.BrowserPool`), and `browser_name` (`:chromium`, `:firefox` or `:webkit`) in
  the context of `setup_all` and the tests.
- Options, as Playwright Test's `use`
  ([Options, devices and projects](https://hexdocs.pm/playwright_ex/test-options.html)), each
  layer over the last per option (a `nil` resets one to the project's, the config's or the
  default): `config :playwright, :test`, a project (`Playwright.Test.parameters/1` with
  `parameterize:`, its `name:` the snapshot templates' `{projectName}`), the module
  (`use Playwright.Case, locale: "de-DE"`) and a describe block or test
  (`@describetag Test.use(timezone_id: "Europe/Berlin")`). Every layer takes the context
  options (`context_options:` is upstream's `contextOptions`, under the flat ones),
  `action_timeout`, `navigation_timeout`, `trace`, `screenshot` and `video`; the worker options
  `browser_name`, `headless`, `channel`, `launch_options` and `connect_options` stop at the
  module.
- A device is options: `use Playwright.Test, Playwright.device("iPhone 13")`, its
  `default_browser_type` picking the browser without a `browser_name`.
- `use Playwright.Test` records each `assert` and `refute` as an `expect` step of the trace, as
  upstream's `expect` is (helper modules `import Playwright.Test.Assertions`; opt out with
  `assert_steps: false`). A module that imports `ExUnit.Assertions` again after the `use`
  doesn't compile (an ambiguous `assert`): drop that import.
- `use Playwright.Test` imports its own `on_exit/1,2`: a test whose body passes but whose
  `on_exit` callback fails counts as failed, as an `afterEach` hook's failure fails it upstream
  (a case template's only with the `use` in its `using`; `ExUnit.Callbacks.on_exit/2` called
  qualified isn't covered). A module that imports `ExUnit.Callbacks` again after the `use`
  doesn't compile a bare `on_exit` call (ambiguous): drop that import.
- `Expect.to_pass/2`, `Expect.poll/3`, `Expect.soft/1` and `Expect.message/2` beside upstream's
  matchers, and `Expect.to_match_snapshot/2`, upstream's `expect(value).toMatchSnapshot()`.
- `Playwright.Test.info/0` (with `attachments` and `project`; in `setup_all` the module's
  `file`, `timeout`, `project` and `use`), `step/2,3`
  and `step_skip/2,3` (in `setup_all` too), `attach/2`, and `fail/0,1,2` and `annotate/1`,
  upstream's `test.fail()` and annotations, as tags.
- Each test's stdout, of its process and the processes it starts, is captured as upstream's
  worker does: in the trace viewer's Console tab and the reports, and still printed
  (`capture_stdout: false` turns it off).
- The reporters, as ExUnit formatters: `Playwright.Test.GitHubFormatter` (`github`),
  `Playwright.Test.HTMLFormatter` (`html`, opened with `mix playwright.show_report`) and
  `Playwright.Test.JSONFormatter` (`json`, to `json_output_file:` or
  `PLAYWRIGHT_JSON_OUTPUT_FILE`). `Playwright.Test.PartitionFormatter` and
  `mix playwright.merge_reports` merge `mix test --partitions` runs into one HTML or JSON report
  (Elixir only: not upstream's `blob` format).
- `Playwright.Test.ServerTrace`: with the app in the test VM, the log lines of the processes
  adopted for a traced test go to its trace, a `server-log` attachment and `error-context.md`,
  and telemetry spans become steps of the trace. Elixir only.

For libraries and docs:

- `__options__/1` on the facade modules and `Isomorphic.LocatorUtils`' selector builders, for
  libraries that build on them: out of HexDocs but stable, changed only with a CHANGELOG note.
- `usage-rules.md` ships in the package: `usage_rules: [:playwright]`.
- Guides: getting started, what's ported, from playwright.dev to Elixir, a cheatsheet, testing
  with ExUnit, options, artifacts, porting Playwright Test specs, events and waiting, network,
  debugging and CI, concurrency, and upgrading from 0.x.

### Changed

- **Breaking:** rewritten as a port of Playwright's JS client: the 0.x modules, guids,
  `Selector`, `EventWaiter`, `subscribe/2` and `send/2` are gone, and behaviour follows
  upstream (unknown options raise, nested maps use JS keys, JS `null` is `:null`, `timeout: 0`
  means no limit, failed bang matchers raise `Playwright.ExpectError`, dialogs without a
  listener are dismissed). The upgrade guide maps each to 1.x.
- **Breaking:** `PlaywrightEx` is renamed `Playwright` and the app `:playwright`; the Hex
  package stays `playwright_ex`, so the dependency needs `hex: :playwright_ex`. Move every
  library that uses PlaywrightEx in the same bump.
- **Breaking:** the client installs its pinned driver (Node and `playwright-core`) with
  `mix playwright.install` or on first start, in place of the npm `playwright` package.
- **Breaking:** Playwright 1.65's own: actions wait for the element to be not inert, cookie
  matching follows RFC 6265, proxy credentials only answer proxy challenges, and text the browser
  doesn't render leaves accessible names and aria snapshots.
- Versions follow Playwright's, so 0.16 is followed by 1.65.0.
- No runtime dependencies: `nimble_options`, `mime` and `websockex` are gone.

## 0.x

The changelog of 0.16 and earlier is
[at v0.16.0](https://github.com/ftes/playwright_ex/blob/v0.16.0/CHANGELOG.md).
