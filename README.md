# Playwright

[![Hex.pm Version](https://img.shields.io/hexpm/v/playwright_ex)](https://hex.pm/packages/playwright_ex)
[![Hex Docs](https://img.shields.io/badge/hex-docs-lightgreen.svg)](https://hexdocs.pm/playwright_ex/)
[![License](https://img.shields.io/hexpm/l/playwright_ex.svg)](https://github.com/ftes/playwright_ex/blob/main/LICENSE)

Elixir client for [Playwright](https://playwright.dev). Automate Chromium, Firefox and WebKit:
end-to-end tests, web scraping, agentic AI.
You can also [automate tabs in your own Chrome or Edge profile](guides/introduction/existing-browser.md)
with the sessions you're already signed into.

It is a 1:1 port of the official JavaScript client. Its API is generated from
Playwright's docs, so the docs at playwright.dev apply. The driver (Node.js and `playwright-core`)
is pinned and installed by Mix, no npm needed. This checkout drives Playwright 1.66.1
(`v1.66.1-noble`). If you install from Hex, run `mix playwright.cli --version` in your
project and use that driver version for Playwright's Docker image tag.

For Phoenix feature tests with the Ecto sandbox, use [Fluffy](https://hex.pm/packages/fluffy),
which is built on this library.

[What's ported](guides/introduction/whats-ported.md) shows which parts of the client and of
Playwright Test are ported.

## Installation

```elixir
def deps do
  [
    {:playwright, "~> 1.66.0", hex: :playwright_ex}
  ]
end
```

The Hex package is `playwright_ex`, the app and modules are `playwright` and `Playwright`.
`hex: :playwright_ex` is required: `playwright` on Hex is another library.

```sh
mix deps.get
mix playwright.install
```

Arguments are `playwright install`'s: `mix playwright.install chromium --with-deps`.

## Versioning

The major and minor versions follow Playwright. The patch counts our fixes and driver patch
updates. Breaking changes ship only with a Playwright minor, so use the three-part `~>`
requirement in [Installation](#installation) to stay on that minor.

## Example

[Take a browser tour](guides/introduction/browser-tour.livemd) in Livebook:
book a ferry seat, check the confirmation and capture a screenshot.

```elixir
alias Playwright.{Browser, BrowserType, Expect, Locator, Page}

{:ok, _} = Playwright.Supervisor.start_link()
browser = BrowserType.launch!(Playwright.chromium(Playwright.instance()))
page = Browser.new_page!(browser)
Page.goto!(page, "https://elixir-lang.org/")
Page.get_by_role(page, :link, name: "Install") |> Locator.click!()
Expect.to_have_title!(page, ~r/Install/)
# Closes the browser and waits for the driver to exit before the VM halts.
Supervisor.stop(Playwright)
```

**For no timeout, pass `timeout: :infinity`;** `0` also means no timeout, unlike Elixir's convention
([details](https://hexdocs.pm/playwright_ex/api-conventions.html#no-timeout)).

## Reading playwright.dev

The [Python docs](https://playwright.dev/python/docs/intro) are the closest read, since the
names match Python's: snake_case, keyword options, `expect_popup`, `eval_on_selector`.
`page.get_by_role("button").click()` is `Page.get_by_role(page, :button) |> Locator.click!()`.

## Guides

- [Getting started](guides/introduction/getting-started.md): install, the driver, a first script, usage rules
  for coding agents.
- [What's ported](guides/introduction/whats-ported.md): the client and Playwright Test, at a glance.
- [From playwright.dev to Elixir](guides/introduction/api-conventions.md): how a JS call reads in
  Elixir.
- [Cheatsheet](guides/introduction/cheatsheet.cheatmd): frequent calls, JS next to Elixir.
- [Testing with ExUnit](guides/testing-with-exunit.md): `Playwright.Test` and `Playwright.Case`,
  recording a test with codegen, assertions, steps; then [browsers, options, devices and projects](guides/test-options.md),
  [artifacts, retries and workers](guides/test-artifacts.md) and
  [porting Playwright Test specs](guides/porting-playwright-test.md).
- [Events and waiting](guides/events-and-waiting.md), [Network](guides/network.md),
  [Debugging and CI](guides/debugging-and-ci.md).
- [Concurrency](guides/concurrency.md): listeners, promises and processes.

Feedback of any shape and size is welcome: [get in touch](https://ftes.de).

## Contributing

See [`CONTRIBUTING.md`](https://github.com/ftes/playwright_ex/blob/main/CONTRIBUTING.md).

## License

Apache-2.0 ([`LICENSE`](https://github.com/ftes/playwright_ex/blob/main/LICENSE)), as the client is a
port of Playwright's: see [`NOTICE`](https://github.com/ftes/playwright_ex/blob/main/NOTICE). Each
ported file starts with its upstream file's copyright header. Releases up to 0.16 were MIT.
