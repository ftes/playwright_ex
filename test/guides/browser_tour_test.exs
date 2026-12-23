defmodule Playwright.Guides.BrowserTourTest do
  # The tour starts the supervisor under its default name.
  use ExUnit.Case, async: false

  alias Playwright.Browser
  alias Playwright.BrowserType
  alias Playwright.Expect
  alias Playwright.Locator
  alias Playwright.Page
  alias Playwright.TestBrowser

  @notebook "guides/introduction/browser-tour.livemd"

  test "ExDoc publishes the tour's attachments beside the notebook" do
    files = Path.join(Path.dirname(@notebook), "files")
    assert Mix.Project.config()[:docs][:assets][files] == "files"
    [_, metadata] = Regex.run(~r/<!-- livebook:(.*) -->/, File.read!(@notebook))

    for %{"type" => "attachment", "name" => name} <- JSON.decode!(metadata)["file_entries"] do
      assert File.regular?(Path.join(files, name))
    end
  end

  test "the tour installs the current Playwright minor release" do
    %{major: major, minor: minor} = Version.parse!(Mix.Project.config()[:version])
    assert File.read!(@notebook) =~ ~s|{:playwright, "~> #{major}.#{minor}.0", hex: :playwright_ex}|
  end

  test "the booking page produces the receipt shown in the tour" do
    notebook = File.read!(@notebook)
    [_, html] = Regex.run(~r/html = """\n(.*?)"""/s, notebook)
    url = "data:text/html;charset=utf-8;base64," <> Base.encode64(html)

    start_supervised!(Playwright.Supervisor)
    browser = BrowserType.launch!(TestBrowser.browser_type(Playwright.instance()))
    page = Browser.new_page!(browser, viewport: %{width: 540, height: 220})
    Page.goto!(page, url)
    Page.get_by_label(page, "Passenger") |> Locator.fill!("Ada")
    Page.get_by_role(page, :button, name: "Reserve") |> Locator.click!()

    receipt = Page.get_by_role(page, :status)
    Expect.to_have_text!(receipt, "Seat 12 reserved for Ada")
    assert notebook =~ "```\n#{Locator.inner_text!(receipt)}\n```"
    assert <<137, "PNG", _::binary>> = Page.screenshot!(page)
    Browser.close!(browser)
  end
end
