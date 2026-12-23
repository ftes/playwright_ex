# Automating your existing browser

You can run an Elixir script against a tab where you're already signed in. For example,
you can collect the titles of reports you have open without putting credentials in the
script. Both connection methods below require `playwright_ex` 1.66 or later.

**Only connect scripts you trust.** Selecting tabs limits which pages a script controls.
It can still read browser-wide data, including cookies for sites in unselected tabs.
Use a separate browser profile to keep other accounts private.

## Share selected tabs with the Playwright Extension

1. Add the [Playwright Extension](https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm)
   to the Chrome or Edge profile you want to use. Open the tabs you want to share.
2. Save the script below as `tabs.exs` in your Mix project. Use `extension://msedge`
   for Edge. You don't need to enable remote debugging or install Playwright's browsers
   for this script.
3. Run `mix run tabs.exs`. On the extension's connection page, select the tabs to share
   and approve the connection. The timeout gives you two minutes to do this.

```elixir
alias Playwright.{Browser, BrowserContext, BrowserType, Page}

{:ok, supervisor} = Playwright.Supervisor.start_link()

try do
  browser =
    Playwright.instance()
    |> Playwright.chromium()
    |> BrowserType.connect_over_cdp!("extension://chrome", timeout: 120_000)

  try do
    for context <- Browser.contexts(browser), page <- BrowserContext.pages(context) do
      IO.puts(Page.title!(page))
    end
  after
    Browser.close!(browser)
  end
after
  Supervisor.stop(supervisor)
end
```

Use `Browser.contexts/1` to get the existing context and `BrowserContext.pages/1` to
find the shared tabs. The script starts its own driver; if your application already
[supervises the driver](getting-started.md#starting-the-driver), omit the supervisor start
and stop. Use `Playwright.instance()` for the default name or pass the registered name,
for example `Playwright.instance(MyApp.PlaywrightDriver)`.

The extension uses the `Default` profile unless you specify a directory, for example
`extension://chrome/Profile 1`. Find the directory at the end of **Profile Path** on
`chrome://version` or `edge://version`. It can differ from the name in the profile menu.
If the browser stores its profiles outside the usual location, both connection methods
accept a URL-encoded `userDataDir` query parameter for the parent directory of the profiles.

### From the terminal

With the extension installed, you can also [explore a bug report](../debugging-and-ci.md#explore-a-bug-report)
in a signed-in tab. Replace the walkthrough's `open` and `close` with `attach` and
`detach`. Approve the connection in the browser before taking the snapshot:

```sh
mix playwright.cli cli -s=bug attach --cdp="extension://chrome/Profile 1"
mix playwright.cli cli -s=bug snapshot
mix playwright.cli cli -s=bug detach
```

### What the script can control

The extension gives the script control of the tabs you select, tabs it opens and tabs
you move into its tab group. A tab belongs to one client at a time. The script can navigate
these tabs and act with your signed-in permissions. The extension refuses browser-wide
changes such as clearing cookies or granting permissions.

For this connection, `Browser.close!/1` disconnects and leaves the browser and tabs open
by default. `Page.close!/1` closes the actual tab. To revoke access yourself, open
**Manage clients** from the extension icon. See the
[extension guide](https://github.com/microsoft/playwright/blob/main/packages/extension/README.md)
for tab groups and restrictions on internal browser pages.

## Connect with remote debugging

If you already have remote debugging enabled, replace `extension://chrome` with
`remote-debugging://chrome` or `remote-debugging://msedge`. This connection spans
browser profiles and has no extension tab picker. Use the extension when you want to
choose individual tabs. Keep debugging endpoints private.

Both methods use the Chrome DevTools Protocol (CDP). Some advanced Playwright features
can behave differently on a browser launched outside Playwright. See
[`BrowserType.connect_over_cdp/3`](`Playwright.BrowserType.connect_over_cdp/3`) for connection
options. To connect to a Playwright server instead, see [Remote browsers](../debugging-and-ci.md#remote-browsers).
