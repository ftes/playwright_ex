defmodule Playwright.Isomorphic.Codegen.ElixirLanguageGeneratorTest do
  # Elixir only: the Elixir generator over each action and signal of codegen/actions.d.ts, with
  # the expectations of tests/library/inspector/cli-codegen-*.spec.ts for JavaScript in Elixir.
  use ExUnit.Case, async: true

  alias Playwright.Isomorphic.Codegen.ElixirLanguageGenerator
  alias Playwright.Isomorphic.Codegen.Language

  @guid "page@1"
  @header %{"browserName" => "chromium", "launchOptions" => %{"headless" => false}, "contextOptions" => %{}}

  defp jsonl(header, actions), do: Enum.map_join([header | actions], "\n", &JSON.encode!/1)

  defp action(name, fields \\ %{}, signals \\ []),
    do: Map.merge(%{"name" => name, "signals" => signals, "pageGuid" => @guid}, fields)

  defp role_button(fields \\ %{}), do: Map.put(fields, "selector", ~s|internal:role=button[name="Submit"i]|)

  defp code(flavour, actions, header \\ @header) do
    code = ElixirLanguageGenerator.generate_from_jsonl(ElixirLanguageGenerator.new(flavour), jsonl(header, actions))
    assert code == IO.iodata_to_binary([Code.format_string!(code), "\n"])
    code
  end

  # The test body's lines, without the module around them.
  defp body(actions, header \\ @header) do
    code(:test, actions, header)
    |> String.split("\n")
    |> Enum.drop_while(&(not String.starts_with?(&1, "  test ")))
    |> Enum.drop(1)
    |> Enum.drop(-3)
    |> Enum.map_join("\n", &String.replace_prefix(&1, "    ", ""))
  end

  defp click(fields \\ %{}),
    do: action("click", Map.merge(role_button(%{"button" => "left", "modifiers" => 0, "clickCount" => 1}), fields))

  test "a test module" do
    assert code(:test, [
             action("openPage", %{"url" => "about:blank"}),
             action("navigate", %{"url" => "https://example.com/"})
           ]) ==
             """
             defmodule RecordedTest do
               use Playwright.Case, async: true

               test "test", %{page: page} do
                 Page.goto!(page, "https://example.com/")
               end
             end
             """
  end

  test "a script" do
    actions = [action("openPage", %{"url" => "https://example.com/"}), click(), action("closePage")]

    assert code(:script, actions) == """
           alias Playwright.{Browser, BrowserContext, BrowserType, Locator, Page}

           {:ok, _} = Playwright.Supervisor.start_link()

           browser =
             Playwright.instance()
             |> Playwright.chromium()
             |> BrowserType.launch!(headless: false)

           context = Browser.new_context!(browser)
           page = BrowserContext.new_page!(context)
           Page.goto!(page, "https://example.com/")
           Page.get_by_role(page, :button, name: "Submit") |> Locator.click!()
           Page.close!(page)

           # ---------------------
           BrowserContext.close!(context)
           Browser.close!(browser)
           Supervisor.stop(Playwright)
           """
  end

  test "the module name" do
    generator = ElixirLanguageGenerator.new(:test, module: "SignUpTest")
    assert ElixirLanguageGenerator.generate_from_jsonl(generator, jsonl(@header, [])) =~ "defmodule SignUpTest do"
  end

  describe "actions" do
    test "click" do
      assert body([click()]) == ~s|Page.get_by_role(page, :button, name: "Submit") \|> Locator.click!()|
    end

    test "dblclick" do
      assert body([click(%{"clickCount" => 2})]) ==
               ~s|Page.get_by_role(page, :button, name: "Submit") \|> Locator.dblclick!()|
    end

    test "click options" do
      click = click(%{"button" => "right", "modifiers" => 10, "clickCount" => 3, "position" => %{"x" => 5, "y" => 6.5}})

      assert body([click]) ==
               """
               Page.get_by_role(page, :button, name: "Submit")
               |> Locator.click!(
                 button: :right,
                 modifiers: [:control_or_meta, :shift],
                 click_count: 3,
                 position: %{x: 5, y: 6.5}
               )\
               """
    end

    test "an unknown button does not create an atom" do
      button = "unknown_button_#{System.unique_integer([:positive])}"
      assert body([click(%{"button" => button})]) =~ ~s(button: "#{button}")
      assert_raise ArgumentError, fn -> String.to_existing_atom(button) end
    end

    test "a button object is rejected before formatting" do
      assert_raise ArgumentError, "click button must be a string", fn ->
        body([click(%{"button" => %{"name" => "right"}})])
      end
    end

    test "hover" do
      assert body([action("hover", role_button())]) ==
               ~s/Page.get_by_role(page, :button, name: "Submit") |> Locator.hover!()/

      assert body([action("hover", role_button(%{"position" => %{"x" => 1, "y" => 2}}))]) ==
               ~s/Page.get_by_role(page, :button, name: "Submit") |> Locator.hover!(position: %{x: 1, y: 2})/
    end

    test "check and uncheck" do
      checkbox = %{"selector" => ~s|internal:role=checkbox[name="Agree"i]|}

      assert body([action("check", checkbox), action("uncheck", checkbox)]) == """
             Page.get_by_role(page, :checkbox, name: "Agree") |> Locator.check!()
             Page.get_by_role(page, :checkbox, name: "Agree") |> Locator.uncheck!()\
             """
    end

    test "fill" do
      fill = action("fill", %{"selector" => ~s|internal:label="Name"i|, "text" => ~S|John "#{1}"|})
      assert body([fill]) == ~S'Page.get_by_label(page, "Name") |> Locator.fill!("John \"\#{1}\"")'
    end

    test "press" do
      textbox = %{"selector" => ~s|internal:role=textbox|}

      assert body([
               action("press", Map.merge(textbox, %{"key" => "Enter", "modifiers" => 0})),
               action("press", Map.merge(textbox, %{"key" => "a", "modifiers" => 2}))
             ]) ==
               """
               Page.get_by_role(page, :textbox) |> Locator.press!("Enter")
               Page.get_by_role(page, :textbox) |> Locator.press!("ControlOrMeta+a")\
               """
    end

    test "setInputFiles" do
      assert body([action("setInputFiles", role_button(%{"files" => ["file-to-upload.txt"]}))]) ==
               ~s/Page.get_by_role(page, :button, name: "Submit")\n|> Locator.set_input_files!("file-to-upload.txt")/

      assert body([action("setInputFiles", role_button(%{"files" => ["a.txt", "b.txt"]}))]) ==
               ~s/Page.get_by_role(page, :button, name: "Submit")\n|> Locator.set_input_files!(["a.txt", "b.txt"])/
    end

    test "select" do
      select = %{"selector" => ~s|internal:label="Pick"i|}

      assert body([
               action("select", Map.put(select, "options", ["b"])),
               action("select", Map.put(select, "options", ["a", "b"]))
             ]) ==
               """
               Page.get_by_label(page, "Pick") |> Locator.select_option!("b")
               Page.get_by_label(page, "Pick") |> Locator.select_option!(["a", "b"])\
               """
    end

    test "navigate" do
      assert body([action("navigate", %{"url" => "https://example.com/a"})]) ==
               ~s|Page.goto!(page, "https://example.com/a")|
    end

    test "assertions" do
      text = %{"selector" => "internal:text=\"Hello\"i"}

      assert body([
               action("assertText", Map.merge(text, %{"text" => "Hello", "substring" => true})),
               action("assertText", Map.merge(text, %{"text" => "Hello", "substring" => false})),
               action("assertVisible", text),
               action("assertChecked", Map.put(text, "checked", true)),
               action("assertChecked", Map.put(text, "checked", false)),
               action("assertValue", Map.put(text, "value", "v")),
               action("assertValue", Map.put(text, "value", ""))
             ]) == """
             Expect.to_contain_text!(Page.get_by_text(page, "Hello"), "Hello")
             Expect.to_have_text!(Page.get_by_text(page, "Hello"), "Hello")
             Expect.to_be_visible!(Page.get_by_text(page, "Hello"))
             Expect.to_be_checked!(Page.get_by_text(page, "Hello"))
             Expect.not_to_be_checked!(Page.get_by_text(page, "Hello"))
             Expect.to_have_value!(Page.get_by_text(page, "Hello"), "v")
             Expect.to_be_empty!(Page.get_by_text(page, "Hello"))\
             """
    end

    test "the script keeps the assertions" do
      assert code(:script, [action("assertVisible", %{"selector" => "internal:text=\"Hello\"i"})]) =~
               ~s|\nExpect.to_be_visible!(Page.get_by_text(page, "Hello"))\n|
    end

    test "assertSnapshot, without the snapshot jsonl.ts drops" do
      # As the driver writes it: `ariaSnapshot: undefined`, so no key.
      snapshot = action("assertSnapshot", %{"selector" => "internal:role=list"})

      assert body([snapshot]) == """
             # Codegen's jsonl output has no aria snapshot: the first run writes it and fails once.
             Expect.to_match_aria_snapshot!(Page.get_by_role(page, :list))\
             """

      assert code(:script, [snapshot]) =~ """
             # Codegen's jsonl output has no aria snapshot: paste it from the Inspector's JavaScript.
             # Expect.to_match_aria_snapshot!(Page.get_by_role(page, :list), "")
             """
    end

    test "assertSnapshot of an action with its snapshot, which the jsonl target doesn't write" do
      snapshot =
        action("assertSnapshot", %{
          "selector" => "internal:role=list",
          "ariaSnapshot" => "- list:\n  - listitem: \"one\\d\""
        })

      assert body([snapshot]) == """
             Expect.to_match_aria_snapshot!(Page.get_by_role(page, :list), ~S\"\"\"
             - list:
               - listitem: "one\\d"
             \"\"\")\
             """
    end

    test "a locator in a frame" do
      # As recorded: a click in `<iframe srcdoc="<button>Inner</button>">`.
      click = click(%{"selector" => ~s|iframe >> internal:control=enter-frame >> internal:role=button[name="Inner"i]|})

      assert body([click]) == """
             Page.locator(page, "iframe")
             |> Locator.content_frame()
             |> FrameLocator.get_by_role(:button, name: "Inner")
             |> Locator.click!()\
             """

      # `Playwright.Case` doesn't alias `FrameLocator`.
      assert code(:test, [click]) =~ "  use Playwright.Case, async: true\n  alias Playwright.FrameLocator\n"

      assert code(:script, [click]) =~
               "alias Playwright.{Browser, BrowserContext, BrowserType, FrameLocator, Locator, Page}\n"
    end
  end

  describe "signals" do
    test "popup" do
      click = click(%{}) |> Map.put("signals", [%{"name" => "popup", "popupPageGuid" => "page@2"}])

      popup_action =
        action("click", role_button(%{"button" => "left", "modifiers" => 0, "clickCount" => 1}))
        |> Map.put("pageGuid", "page@2")

      assert body([click, popup_action]) == """
             page1 =
               Page.expect_popup!(page, fn ->
                 Page.get_by_role(page, :button, name: "Submit") |> Locator.click!()
               end)

             Page.get_by_role(page1, :button, name: "Submit") |> Locator.click!()\
             """
    end

    test "an unused popup or download is bound with an underscore" do
      click = click(%{}) |> Map.put("signals", [%{"name" => "popup", "popupPageGuid" => "page@2"}])
      assert body([click]) =~ ~r/^_page1 =\n  Page.expect_popup!/
    end

    test "download" do
      click = click(%{}) |> Map.put("signals", [%{"name" => "download", "downloadAlias" => "1"}])

      assert body([click]) == """
             _download1 =
               Page.expect_download!(page, fn ->
                 Page.get_by_role(page, :button, name: "Submit") |> Locator.click!()
               end)\
             """
    end

    test "popup and download" do
      signals = [%{"name" => "popup", "popupPageGuid" => "page@2"}, %{"name" => "download", "downloadAlias" => ""}]

      assert body([Map.put(click(), "signals", signals)]) == """
             page1_promise = Page.wait_for_event(page, :popup)
             download_promise = Page.wait_for_event(page, :download)
             Page.get_by_role(page, :button, name: "Submit") |> Locator.click!()
             _page1 = Playwright.Promise.await!(page1_promise)
             _download = Playwright.Promise.await!(download_promise)\
             """
    end

    test "dialog" do
      code = code(:test, [Map.put(click(), "signals", [%{"name" => "dialog", "dialogAlias" => ""}])])
      assert code =~ "  use Playwright.Case, async: true\n  alias Playwright.Dialog\n"

      assert code =~ """
                 Page.once(page, :dialog, fn dialog ->
                   IO.puts("Dialog message: \#{Dialog.message(dialog)}")
                   Dialog.dismiss(dialog)
                 end)

                 Page.get_by_role(page, :button, name: "Submit") |> Locator.click!()
             """
    end

    test "expect, with generateExpectSignal" do
      # As recorded (a double click that renames the button), and as jsonl.ts writes it with
      # generateExpectSignal on: the signal stays on the action, and an assertVisible line follows.
      dblclick =
        click(%{"selector" => ~s|internal:role=button[name="Dbl"i]|, "clickCount" => 2})
        |> Map.put("signals", [%{"name" => "expect", "selector" => ~s|internal:role=button[name="dbl"i]|}])

      assert_visible = action("assertVisible", %{"selector" => ~s|internal:role=button[name="dbl"i]|})
      expected_call = ~s|Page.get_by_role(page, :button, name: "Dbl") \|> Locator.dblclick!()|
      assert body([dblclick]) == expected_call

      assert body([dblclick, assert_visible], Map.put(@header, "generateExpectSignal", true)) == """
             #{expected_call}
             Expect.to_be_visible!(Page.get_by_role(page, :button, name: "dbl"))\
             """
    end
  end

  describe "options" do
    test "context options" do
      header =
        put_in(@header["contextOptions"], %{
          "colorScheme" => "light",
          "ignoreHTTPSErrors" => true,
          "httpCredentials" => %{"username" => "user", "password" => "pass"},
          "viewport" => %{"width" => 1280, "height" => 720}
        })

      assert code(:test, [], header) =~
               ~s|use Playwright.Case,\n    async: true,\n    color_scheme: :light,\n    http_credentials: %{password: "pass", username: "user"},\n    ignore_https_errors: true,\n    viewport: %{height: 720, width: 1280}\n|

      assert code(:script, [], header) =~
               ~s|Browser.new_context!(browser,\n    color_scheme: :light,|
    end

    test "a device" do
      device = Playwright.Isomorphic.DeviceDescriptors.device_descriptors()["Pixel 2"]

      context_options =
        Map.new(device, fn {k, v} ->
          {to_string(k), if(is_map(v), do: Map.new(v, fn {k, v} -> {to_string(k), v} end), else: v)}
        end)
        |> Map.delete("defaultBrowserType")

      header = Map.merge(@header, %{"deviceName" => "Pixel 2", "contextOptions" => context_options})
      assert code(:test, [], header) =~ ~s|use Playwright.Case, [async: true] ++ Playwright.device("Pixel 2")\n|
      assert code(:script, [], header) =~ ~s|context = Browser.new_context!(browser, Playwright.device("Pixel 2"))\n|

      header = put_in(header["contextOptions"]["locale"], "de-DE")

      assert code(:test, [], header) =~
               ~s|use Playwright.Case, [async: true] ++ Playwright.device("Pixel 2") ++ [locale: "de-DE"]\n|
    end

    test "launch options" do
      header = put_in(@header["launchOptions"], %{"channel" => "chrome", "headless" => false})
      assert code(:script, [], header) =~ ~s/|> BrowserType.launch!(headless: false, channel: "chrome")/
    end

    test "--save-har replays the HAR" do
      header = put_in(@header["contextOptions"], %{"recordHar" => %{"path" => "a.har", "urlFilter" => "**/api/**"}})
      assert code(:test, [], header) =~ ~s|Page.route_from_har!(page, "a.har", url: "**/api/**")|

      assert code(:script, [], header) =~
               ~s|context = Browser.new_context!(browser)\nBrowserContext.route_from_har!(context, "a.har")|
    end

    test "--save-storage" do
      code = code(:script, [], Map.put(@header, "saveStorage", "auth.json"))
      assert code =~ ~s|BrowserContext.storage_state!(context, path: "auth.json")\nBrowserContext.close!(context)|
      refute code(:test, [], Map.put(@header, "saveStorage", "auth.json")) =~ "storage_state"
    end
  end

  describe "Language" do
    test "keyboard modifiers" do
      assert Language.to_keyboard_modifiers(1 + 4 + 8) == ["Alt", "ControlOrMeta", "Shift"]
      assert Language.from_keyboard_modifiers(["Alt", "Meta", "Shift"]) == 13
    end

    test "click options" do
      assert Language.to_click_options_for_source_code(%{"button" => "left", "modifiers" => 0, "clickCount" => 2}) == []
    end

    test "sanitize device options" do
      assert Language.sanitize_device_options(%{"a" => 1, "b" => %{"x" => 1}}, %{"a" => 1, "b" => %{"x" => 2}, "c" => 3}) ==
               %{"b" => %{"x" => 2}, "c" => 3}
    end
  end
end
