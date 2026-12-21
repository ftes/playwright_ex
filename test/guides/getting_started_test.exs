defmodule Playwright.Guides.GettingStartedTest do
  # The snippets of `guides/introduction/getting-started.md`, routed instead of the network. Not
  # async: the first script starts the supervisor under its default name, and the logging
  # snippet sets a global level.
  use ExUnit.Case, async: false

  alias Playwright.Browser
  alias Playwright.BrowserContext
  alias Playwright.BrowserType
  alias Playwright.Locator
  alias Playwright.Page
  alias Playwright.Route
  alias Playwright.TestBrowser

  @moduletag :tmp_dir

  defp serve(target, html) do
    route = fn route -> Route.fulfill(route, body: html, content_type: "text/html") end

    case target do
      %Page{} -> Page.route!(target, "**/*", route)
      %BrowserContext{} -> BrowserContext.route!(target, "**/*", route)
    end
  end

  test "supervision tree" do
    children = [
      {Playwright.Supervisor, name: MyApp.PlaywrightDriver}
    ]

    {:ok, _} = start_supervised(%{id: MyApp, start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]}})
    playwright = Playwright.instance(MyApp.PlaywrightDriver)
    assert %Playwright{} = playwright
  end

  test "first script (default supervisor name)", %{tmp_dir: tmp_dir} do
    {:ok, _} = start_supervised(Playwright.Supervisor)
    # The guide uses `Playwright.chromium()`; the suite runs the browser under test.
    browser = Playwright.instance() |> TestBrowser.browser_type() |> BrowserType.launch!()
    page = Browser.new_page!(browser)
    serve(page, "<title>Playwright</title>")
    Page.goto!(page, "https://playwright.dev/")
    assert Page.title!(page) == "Playwright"
    path = Path.join(tmp_dir, "example.png")
    Page.screenshot!(page, path: path)
    assert File.exists?(path)

    context = Browser.new_context!(browser, base_url: "http://localhost:4000")
    serve(context, "<title>Home</title>")
    page = BrowserContext.new_page!(context)
    Page.goto!(page, "/")
    assert Page.url(page) == "http://localhost:4000/"

    BrowserContext.set_default_timeout(context, 5_000)
    BrowserContext.set_default_navigation_timeout(context, 10_000)
    BrowserContext.close!(context)

    Browser.close!(browser)
  end

  test "finding elements" do
    {:ok, _} = start_supervised(Playwright.Supervisor)
    browser = Playwright.instance() |> TestBrowser.browser_type() |> BrowserType.launch!()
    page = Browser.new_page!(browser)

    serve(page, """
    <button onclick="document.title = 'saved'">Save</button>
    <ul>
      <li>Apple <button onclick="document.title = 'apple'">Buy</button></li>
      <li>Pear <button>Buy</button></li>
    </ul>
    """)

    Page.goto!(page, "https://playwright.dev/")
    Page.get_by_role(page, :button, name: "Save") |> Locator.click!()
    assert Page.title!(page) == "saved"

    Page.get_by_role(page, :listitem)
    |> Locator.filter(has_text: "Apple")
    |> Locator.get_by_role(:button, name: "Buy")
    |> Locator.click!()

    assert Page.title!(page) == "apple"

    assert {:error, %Playwright.PlaywrightError{message: message}} =
             Page.get_by_role(page, :button, name: "Buy") |> Locator.click(timeout: 1_000)

    assert message =~ "strict mode violation"
    Browser.close!(browser)
  end

  test "logging" do
    on_exit(fn -> Logger.delete_application_level(:playwright) end)
    assert :ok = Logger.put_application_level(:playwright, :info)
  end
end

defmodule Playwright.Guides.VisibleLocatorsTest do
  use Playwright.Case, locate_only_visible: true

  test "locating only visible elements", %{page: page} do
    Page.set_content!(page, """
    <nav data-testid="menu" hidden>Mobile</nav>
    <nav data-testid="menu">Desktop</nav>
    """)

    menu = Page.get_by_test_id(page, "menu")
    Expect.to_have_count!(menu, 1)
    menu |> Locator.filter(visible: false) |> Expect.to_have_count!(1)
    Expect.to_have_text!(menu, "Desktop")
    menu |> Locator.filter(visible: false) |> Expect.to_have_text!("Mobile")
  end
end
