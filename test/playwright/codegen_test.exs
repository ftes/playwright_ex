defmodule Playwright.CodegenTest do
  # Elixir only: codegen end to end. The driver's recorder runs headless (its Inspector too, as
  # the driver is under test), the page gets trusted input as upstream's inspector tests give it
  # (tests/library/inspector/inspectorTest.ts), and the Elixir written from the `jsonl` output
  # must be formatted and do the same on a fresh page.
  @upstream nil
  use Playwright.UpstreamCase, async: true

  alias Playwright.{BrowserContext, ConsoleMessage, Expect, FrameLocator, Keyboard, Locator, Mouse, Page}
  alias Playwright.Isomorphic.Codegen.ElixirLanguageGenerator
  alias Playwright.Runtime.Facade

  @moduletag :page
  @moduletag timeout: 120_000

  @html """
  <input placeholder="Name">
  <label><input type="checkbox"> Agree</label>
  <select aria-label="Size"><option>S</option><option>M</option></select>
  <button onclick="document.querySelector('output').textContent = 'Saved ' + document.querySelector('input').value">Save</button>
  <output></output>
  <iframe srcdoc="<button onclick='this.textContent = &quot;Clicked&quot;'>Inner</button>"></iframe>
  <ul><li>one</li><li>two</li></ul>
  """

  defp click(page, locator) do
    box = Locator.bounding_box!(locator)
    Mouse.click!(Page.mouse(page), box.x + box.width / 2, box.y + box.height / 2)
  end

  test "records actions as Elixir that replays them", %{context_factory: context_factory, page: replay_page} do
    jsonl_file = Path.join(System.tmp_dir!(), "codegen-#{System.pid()}-#{System.unique_integer([:positive])}.jsonl")
    on_exit(fn -> File.rm(jsonl_file) end)
    context = context_factory.([])

    Facade.call(nil, fn ->
      Playwright.Client.BrowserContext._show_recorder(context, %{
        language: "jsonl",
        mode: "recording",
        omitCallTracking: true,
        outputFile: jsonl_file
      })
    end)

    page = BrowserContext.new_page!(context)
    url = "data:text/html," <> URI.encode(@html)

    Page.expect_console_message!(page, fn -> Page.goto!(page, url) end, fn message ->
      ConsoleMessage.text(message) == "Recorder script ready for test"
    end)

    click(page, Page.get_by_placeholder(page, "Name"))
    Keyboard.type!(Page.keyboard(page), "Ada")
    click(page, Page.get_by_role(page, :checkbox))
    Page.get_by_label(page, "Size") |> Locator.select_option!("M")
    click(page, Page.get_by_role(page, :button, name: "Save"))
    click(page, Page.frame_locator(page, "iframe") |> FrameLocator.get_by_role(:button, name: "Inner"))
    # An aria snapshot assertion, through the recorder's toolbar in the page.
    Page.locator(page, "x-pw-tool-item.snapshot") |> Locator.click!()
    click(page, Page.get_by_role(page, :list))

    Expect.poll!(
      fn ->
        case File.read(jsonl_file) do
          {:ok, jsonl} -> jsonl
          {:error, _} -> ""
        end
      end,
      &assert(&1 =~ ~s|"name":"assertSnapshot"|),
      timeout: 10_000
    )

    jsonl = File.read!(jsonl_file)

    code = ElixirLanguageGenerator.generate_from_jsonl(ElixirLanguageGenerator.new(:test, module: "SaveTest"), jsonl)
    assert code == IO.iodata_to_binary([Code.format_string!(code), "\n"])

    assert code =~ """
               Page.get_by_role(page, :textbox, name: "Name") |> Locator.fill!("Ada")
               Page.get_by_role(page, :checkbox, name: "Agree") |> Locator.check!()
               Page.get_by_label(page, "Size") |> Locator.select_option!("M")
               Page.get_by_role(page, :button, name: "Save") |> Locator.click!()

               Page.locator(page, "iframe")
               |> Locator.content_frame()
               |> FrameLocator.get_by_role(:button, name: "Inner")
               |> Locator.click!()

               # Codegen's jsonl output has no aria snapshot: the first run writes it and fails once.
               Expect.to_match_aria_snapshot!(Page.get_by_role(page, :list))
           """

    assert {:defmodule, _, _} = Code.string_to_quoted!(code)

    # The test's body, run on a page of its own with the module's aliases and `Playwright.Case`'s.
    # Without the snapshot assertion, which would write a snapshot of this test.
    lines = String.split(code, "\n")
    aliases = Enum.filter(lines, &String.starts_with?(&1, "  alias "))

    body =
      lines
      |> Enum.drop_while(&(&1 != ~s|  test "test", %{page: page} do|))
      |> Enum.drop(1)
      |> Enum.drop(-3)
      |> Enum.reject(&(&1 =~ ~r/aria snapshot|to_match_aria_snapshot/))

    case_aliases = "alias Playwright.{Browser, BrowserContext, Expect, Keyboard, Locator, Mouse, Page, Test}"
    Code.eval_string(Enum.join([case_aliases | aliases] ++ body, "\n"), page: replay_page)

    Expect.to_have_text!(Page.locator(replay_page, "output"), "Saved Ada")
    Expect.to_be_checked!(Page.get_by_role(replay_page, :checkbox))
    Expect.to_have_value!(Page.get_by_label(replay_page, "Size"), "M")
    Expect.to_have_text!(Page.frame_locator(replay_page, "iframe") |> FrameLocator.get_by_role(:button), "Clicked")

    script = ElixirLanguageGenerator.generate_from_jsonl(ElixirLanguageGenerator.new(:script), jsonl)
    assert script == IO.iodata_to_binary([Code.format_string!(script), "\n"])
    assert script =~ ~s|context = Browser.new_context!(browser)\npage = BrowserContext.new_page!(context)\n|
  end
end
