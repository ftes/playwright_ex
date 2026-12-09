# Upgrading from 0.x

1.x does not evolve 0.16's API: it is a port of Playwright's JS client, so
[playwright.dev](https://playwright.dev/docs/api/class-playwright) applies. Port each 0.x call by
what it does: find the JS method for it, then its Elixir name with
[From playwright.dev to Elixir](introduction/api-conventions.md).

## Setup

```elixir
{:playwright, "~> 1.65.0", hex: :playwright_ex}
```

- **Names**: the app is `:playwright` and the modules are `Playwright.*`: `PlaywrightEx.Page` is
  `Playwright.Page`. A module of your own named `Playwright` (`alias MyApp.Playwright`) shadows
  them: alias it `as: MyPlaywright`, or write `Elixir.Playwright.Page`.
- **npm**: drop the npm `playwright` package. `mix playwright.install` installs the pinned driver
  and its browsers; run it in the env the dependency is in (`MIX_ENV=test` for a test-only one),
  in CI too, with `chromium --with-deps` on Linux
  ([Installation](introduction/getting-started.md#installation)). An npm CLI you keep with
  `executable:` must be `Playwright.Driver.version/0`'s version: nothing checks it.
- **Config**: delete `config :playwright_ex, fail_on_unknown_opts: ...`: unknown options always
  raise `ArgumentError` now, where 0.16 passed them on.
- **Dependencies**: 1.x has none at runtime: add `nimble_options`, `mime` or `websockex` yourself
  if you used them through 0.x. CI tests it down to Elixir 1.18 on OTP 27.
- **Logging**: each call logs at `:debug`
  ([Logging](introduction/getting-started.md#logging) silences it).
- **License**: Apache-2.0 (0.x stays MIT), as a port of Playwright's client. It adds obligations
  only if you redistribute the code: keep `LICENSE`, `NOTICE` and the files' copyright headers,
  and mark the files you change.

From a 0.17 RC (`PlaywrightEx.*` already the JS port): rename `PlaywrightEx` to `Playwright`,
`PlaywrightEx.playwright/0` to `Playwright.instance/0`, `mix playwright_ex.*` to
`mix playwright.*` and `config :playwright_ex, :expect` to `config :playwright, :test, expect:`.

## Calls

- **Handles, not guids**: calls take the structs calls return (`Browser`, `BrowserContext`,
  `Page`, `Frame`, `Locator`), with no `connection:`. `Playwright.BrowserContext.new_page/1`
  returns the page: use its functions and locators rather than its
  `Playwright.Page.main_frame/1`.
- **Arguments**: JS's positional arguments are positional
  (`Page.goto(page, url)`, not `url:`), and the options come last.
- **Results**: a call JS returns nothing from returns `:ok`, not `{:ok, _}`. The tuple form
  returns `{:error, e}` only for Playwright's errors, with an exception struct
  (`%Playwright.TimeoutError{}`, not `%{error: %{name: "TimeoutError"}}`), and the bang form
  raises it ([Results](introduction/api-conventions.md#results-tuple-or-bang)).
- **Maps use JS keys**: options' nested maps and results keep JS's camelCase, where 0.16
  converted them: a cookie is `%{sameSite: "Lax", httpOnly: true}`. A JS `null` inside a value
  (an `evaluate` result) comes back as `:null`; a result that can be missing is `nil`
  ([Options](introduction/api-conventions.md#options),
  [`nil` and `:null`](introduction/api-conventions.md#enums-nil-and-null)).
- **Timeouts**: `timeout:` is optional, with defaults per context
  ([Timeouts](introduction/getting-started.md#timeouts)). **`timeout: 0` means no limit**: in
  0.x it failed at once without sending the command (frame URL and load-state waits checked
  once). For a one-off check, use a read that doesn't wait, such as
  `Playwright.Locator.is_visible/2`.
- **Calls without a timeout**: where JS takes no `timeout:` (`evaluate`, `title`, `content`,
  cookies, `close`, `Download.save_as/2`), there is none: outside a `Playwright.Test` test the
  call can wait without limit, where 0.16 bounded every call.
- **Raw protocol** (`PlaywrightEx.send/2`, `Connection.initializer!/2`, `update_subscription`):
  gone. Call the method JS has (`Playwright.Page.set_viewport_size/2`), and read objects with
  their functions (`Playwright.Response.status/1`).

## What replaces what

- **`PlaywrightEx.Supervisor`**: `Playwright.Supervisor` takes `:name`, `:executable`, `:node`,
  `:cache_dir` and `:env` (defaults from `config :playwright, :driver`, see `Playwright.Driver`);
  no `timeout:` or `js_logger:`. `Playwright.instance/1` takes the `:name` (default
  `Playwright`).
- **`launch_browser/2`**: `Playwright.instance() |> Playwright.chromium()` (or `firefox/1`,
  `webkit/1`) and `Playwright.BrowserType.launch!/2`.
- **`ws_endpoint:`**: `Playwright.BrowserType.connect!/3` on the browser type, through the local
  driver; the server must run Playwright 1.65
  ([Remote browsers](debugging-and-ci.md#remote-browsers)).
- **`Selector`**: a locator, such as `Playwright.Page.get_by_role/3`. Its strings still work as
  selectors (`Playwright.Page.locator/3`).
- **`EventWaiter`, `Page.expect_download/2` and `await_download/1`**: start the wait before the
  action, with `Playwright.Page.expect_download!/3` and the other `expect_*` functions, which
  take the action as a callback, or `Playwright.Page.wait_for_event/3` and
  `Playwright.Promise.await!/1`
  ([Events and waiting](events-and-waiting.md#one-event-start-the-wait-then-act)). Events are
  objects, not maps: `Playwright.ConsoleMessage.text/1`, not `event.params.text` (a WebSocket
  frame is a `%{payload: data}` map).
- **`subscribe/2` and `js_logger:`**: listeners, as in JS: `Playwright.BrowserContext.on/3` with
  `:console` and `:web_error`, `Playwright.Page.on/3` with `:dialog`, `:request`, `:response` or
  `:web_socket`, `Playwright.WebSocket.on/3` with `:frame_sent` and `:frame_received`
  ([Events and waiting](events-and-waiting.md#every-event-listeners)).
- **`Frame.expect/2`, `expect_result/2`, `Page.expect_url/2`, `expect_screenshot/2`**:
  `Playwright.Expect`'s matchers (`to_be_visible/2`, `to_have_url/3`, `to_have_screenshot/2`).
- **`evaluate`**: `Playwright.Page.evaluate/4` takes the JS source and its argument, without
  `is_function:`
  ([`evaluate` takes JS source](introduction/api-conventions.md#evaluate-takes-js-source)).
- **Screenshots**: `Playwright.Page.screenshot/2` returns the image's bytes, not base64.
- **`Route`, `Download`, `Artifact`, `FilePayload`**: `Playwright.Route` and
  `Playwright.Download` are the JS classes ([Network](network.md#mocking-with-routes),
  [Downloads](events-and-waiting.md#downloads)); a download's artifact is internal, and a file
  payload is a map ([File choosers](events-and-waiting.md#file-choosers)). `Route.fulfill`'s
  `path:` infers the content type without `mime`.
- **Flat helpers** (`clock_*`, `credentials_*`, `Tracing.tracing_*`, `register_selector_engine`,
  `mouse_*`): the JS objects behind them, from `Playwright.BrowserContext.clock/1`,
  `credentials/1` and `tracing/1`, `Playwright.selectors/1` and `Playwright.Page.mouse/1`, as
  `Playwright.Clock.install/2` or `Playwright.Mouse.move/4`. A tracing group is
  `Playwright.Tracing.group/3` and `group_end/1`, not a callback.
- **Hand-rolled test setup**: `use Playwright.Case` gives each test a `page` from a pooled browser
  and closes it ([Testing with ExUnit](testing-with-exunit.md)).
- **PhoenixTest.Playwright**: no release supports 1.x yet: stay on playwright_ex 0.16 until one
  does, then upgrade both in the same bump.
- **Gone without a JS equivalent**: tracing's `coverage:` (`Playwright.Page.coverage/1` collects
  Chromium's V8 coverage, not Istanbul's), a route's `on_error: :message` (a handler's error
  fails the test, unless `unroute_all` ignores errors), `Frame.snapshot/2` and
  `document_request/2`. `Frame.aria_snapshot_json/2` is `Playwright.Locator.aria_snapshot_json/2`.
