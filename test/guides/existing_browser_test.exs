defmodule Playwright.Guides.ExistingBrowserTest do
  use ExUnit.Case, async: true

  alias Playwright.{Browser, BrowserContext, BrowserType, Expect, Page}

  if Playwright.TestBrowser.name() != "chromium", do: @moduletag(skip: "Chromium CDP only")

  @tag :tmp_dir
  test "read existing tabs and disconnect without closing them", %{tmp_dir: dir} do
    name = __MODULE__
    start_supervised!({Playwright.Supervisor, name: name})
    chromium = Playwright.chromium(Playwright.instance(name))
    host = BrowserType.launch_persistent_context!(chromium, dir, args: ["--remote-debugging-port=0"])

    try do
      [tab | _] = BrowserContext.pages(host)
      Page.set_content!(tab, "<title>Weekly report</title>")
      # Use an isolated CDP endpoint in place of the interactive extension picker.
      active_port =
        Expect.to_pass!(fn ->
          value = File.read!(Path.join(dir, "DevToolsActivePort"))
          assert value =~ ~r|^\d+\n/devtools/browser/.+|
          value
        end)

      [port | _] = String.split(active_port, "\n")
      browser = BrowserType.connect_over_cdp!(chromium, "http://127.0.0.1:#{port}", timeout: 120_000)

      try do
        titles = for context <- Browser.contexts(browser), page <- BrowserContext.pages(context), do: Page.title!(page)
        assert "Weekly report" in titles
      after
        Browser.close!(browser)
      end

      assert Page.title!(tab) == "Weekly report"
    after
      BrowserContext.close!(host)
    end
  end
end
