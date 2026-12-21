# Upgrading from 0.x

1.x is a complete rewrite: a port of Playwright's JS client, consistent with
[playwright.dev](https://playwright.dev/docs/api/class-playwright) except where
[What's ported](introduction/whats-ported.md#differs-on-purpose) says otherwise. Port each 0.x
call by what it does: find the JS method for it, then its Elixir name with
[From playwright.dev to Elixir](introduction/api-conventions.md).

Using PhoenixTest.Playwright? No release of it supports 1.x yet: stay on playwright_ex 0.16
until one does, then upgrade both in the same bump.

## Setup

Replace the 0.x dependency in `mix.exs` with the one in [Installation](../README.md#installation).

- **Names**: the app is `:playwright` and the modules are `Playwright.*` (`PlaywrightEx.Page` is
  `Playwright.Page`). A module of your own named `Playwright` shadows them: alias it
  `as: MyPlaywright`.
- **npm**: drop the npm `playwright` package; `mix playwright.install` installs the pinned driver
  and browsers, locally and in CI ([Installation](introduction/getting-started.md#installation)).
- **Config**: replace `config :playwright_ex, ...` with `config :playwright, :driver` and
  `config :playwright, :test`, the only keys 1.x reads (see `Playwright.Driver` and
  `Playwright.Test`).

## Behaviour changes

These compile, then behave differently:

- **`timeout: 0` means no limit**: 0.x didn't wait. For a one-off check, use a read that
  doesn't wait, such as `Playwright.Locator.is_visible/2`
  ([Timeouts](introduction/getting-started.md#timeouts)).
- **Some calls have no timeout**: where JS takes none (`evaluate`, `title`, `content`, cookies,
  `close`), outside a `Playwright.Test` test the call can wait without limit.
- **Results**: a call JS returns nothing from returns `:ok`, not `{:ok, _}`; errors are exception
  structs (`%Playwright.TimeoutError{}`), not maps
  ([Results](introduction/api-conventions.md#results-tuple-or-bang)).
- **JS keys and `:null`**: nested maps keep JS's camelCase (`%{sameSite: "Lax"}`), where 0.x
  converted them, and a JS `null` inside a value comes back as `:null`
  ([`nil` and `:null`](introduction/api-conventions.md#enums-nil-and-null)).
- **Unknown options raise**, where 0.x passed them on.
- **Dialogs without a listener are dismissed**: register `Playwright.Page.on/3` with `:dialog`
  before the action ([Dialogs](events-and-waiting.md#dialogs)).

## What replaces what

| 0.x | 1.x |
|---|---|
| guids, `connection:` | the structs calls return (`Page`, `Locator`, ...) |
| `PlaywrightEx.Supervisor` | `Playwright.Supervisor` (`:name`, `:executable`, `:node`, `:cache_dir`, `:env`); `Playwright.instance/1` |
| `launch_browser/2` | `Playwright.instance() \|> Playwright.chromium() \|> Playwright.BrowserType.launch!()` |
| `ws_endpoint:` | `Playwright.BrowserType.connect!/3` ([Remote browsers](debugging-and-ci.md#remote-browsers)) |
| `Selector` | locators (`Playwright.Page.get_by_role/3`); its strings work in `Playwright.Page.locator/3` |
| `EventWaiter`, `expect_download/2` + `await_download/1` | `Playwright.Page.expect_download!/3` and the other `expect_*`, or `wait_for_event/3` ([Events and waiting](events-and-waiting.md#one-event-start-the-wait-then-act)) |
| `subscribe/2`, `js_logger:` | `on/3` listeners (`:console`, `:request`, `:dialog`, ...) ([Listeners](events-and-waiting.md#every-event-listeners)) |
| event `params` maps | the event's functions (`Playwright.ConsoleMessage.text/1`); a WebSocket frame is `%{payload: data}` |
| `send/2`, `Connection.initializer!/2` | the JS method (`Playwright.Page.set_viewport_size/2`) |
| `Frame.expect/2`, `Page.expect_url/2`, `expect_screenshot/2` | `Playwright.Expect` (`to_be_visible/2`, `to_have_url/3`, `to_have_screenshot/2`) |
| `evaluate` with `is_function:` | `Playwright.Page.evaluate/4` with JS source ([`evaluate`](introduction/api-conventions.md#evaluate-takes-js-source)) |
| `Route`, `Download`, `FilePayload`, `Artifact` | `Playwright.Route` and `Playwright.Download`, the JS classes ([Network](network.md#mocking-with-routes)); a file payload is a map, a download's artifact internal |
| base64 screenshots | `Playwright.Page.screenshot/2` gives bytes |
| `clock_*`, `credentials_*`, `mouse_*` | `BrowserContext.clock/1`, `credentials/1`, `Page.mouse/1` |
| `Tracing.tracing_*`, `group/3` with a callback | `BrowserContext.tracing/1`; `Tracing.group/3` and `group_end/1` |
| `register_selector_engine/2` | `Playwright.selectors/1` |
| `Frame.aria_snapshot_json/2` | `Playwright.Locator.aria_snapshot_json/2` |
| hand-rolled test setup | `use Playwright.Case` ([Testing with ExUnit](testing-with-exunit.md)) |
| tracing's `coverage:` | gone (`Playwright.Page.coverage/1` is Chromium's V8 coverage) |
| route `on_error: :message` | gone (a handler's error fails the test, unless `unroute_all` ignores errors) |
| `Frame.snapshot/2`, `document_request/2` | gone |
