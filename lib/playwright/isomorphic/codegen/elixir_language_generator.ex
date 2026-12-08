# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Isomorphic.Codegen.ElixirLanguageGenerator do
  @upstream "packages/isomorphic/codegen/javascript.ts"
  @moduledoc """
  Port of `#{@upstream}`'s `JavaScriptLanguageGenerator` as codegen's Elixir language generator:
  the same actions and signals (`codegen/actions.d.ts`), written as calls of this library's facade,
  as upstream's Python, Java and C# generators write theirs. `mix playwright.codegen` feeds it the
  driver's `jsonl` target (`generate_from_jsonl/2`).

  Its two flavours are upstream's two: `:test` (`playwright-test`) writes an ExUnit module on
  `Playwright.Case`, `:script` (`javascript`, the library) a script that starts a driver, launches
  the browser and closes it at the end. The generator is a struct: `generate_action/3` returns the
  code with the generator, which keeps the page aliases.

  Deviations: the script flavour keeps the assertions (upstream comments them out, as a library
  script has no `expect`; `Playwright.Expect` works outside a test); a popup or download wait is
  the callback form (`Page.expect_popup!(page, fn -> ... end)`), or `Page.wait_for_event/2`
  promises when one action has both, where upstream starts each wait before the action and awaits
  it after; the dialog listener prints with `IO.puts/1`; the context options are the module's
  `use Playwright.Case` options or `Browser.new_context!/2`'s, with the facade's keys and enum
  atoms; the code is formatted by `Code.format_string!/2`. An `assertSnapshot` without its
  snapshot (the driver's `jsonl` target drops it) is `Expect.to_match_aria_snapshot!/1` in a test,
  which writes the snapshot file on the first run, and a comment in a script.

  Elixir only: `generate_from_jsonl/2`, the `alias` lines of the modules the code uses, and a
  popup or download nothing uses later bound with an underscore (`_page1`), so it compiles
  without warnings.
  """

  import Playwright.Isomorphic.Codegen.Language,
    only: [expect_signal_action: 2, sanitize_device_options: 2, to_click_options_for_source_code: 1, to_signal_map: 1]

  import Playwright.Isomorphic.StringUtils, only: [to_snake_case: 1]

  alias Playwright.Isomorphic.Codegen.Language
  alias Playwright.Isomorphic.LocatorGenerators

  # groupName, highlighter  -- not ported: the Inspector's language menu
  # Elixir only: `module`, the test module's name.
  defstruct id: "elixir-test", name: "Test", _isTest: true, _pageAliases: %{}, module: "RecordedTest"

  @doc """
  A generator: `flavour` `:test` or `:script`; `module:` names the test module (default
  `RecordedTest`).
  """
  # constructor
  def new(flavour \\ :test, opts \\ []) when flavour in [:test, :script] do
    is_test = flavour == :test

    %__MODULE__{
      id: if(is_test, do: "elixir-test", else: "elixir"),
      name: if(is_test, do: "Test", else: "Library"),
      _isTest: is_test,
      module: Keyword.get(opts, :module, "RecordedTest")
    }
  end

  def reset(this), do: %{this | _pageAliases: %{}}

  defp _page_alias(this, page_guid) do
    case this._pageAliases do
      %{^page_guid => alias} ->
        {alias, this}

      aliases ->
        alias = "page" <> if(map_size(aliases) == 0, do: "", else: Integer.to_string(map_size(aliases)))
        {alias, %{this | _pageAliases: Map.put(aliases, page_guid, alias)}}
    end
  end

  def generate_action(this, action_in_context, options) do
    action = action_in_context["action"]
    # Resolve before the early return, so that pages are named in the order they are opened.
    {page_alias, this} = _page_alias(this, action_in_context["pageGuid"])

    cond do
      this._isTest and action["name"] in ["openPage", "closePage"] ->
        {"", this}

      action["name"] == "openPage" ->
        goto =
          if action["url"] && action["url"] not in ["about:blank", "chrome://newtab/"],
            do: ["Page.goto!(#{page_alias}, #{quote_text(action["url"])})"],
            else: []

        {Enum.join(["#{page_alias} = BrowserContext.new_page!(context)" | goto], "\n"), this}

      true ->
        subject = page_alias
        signals = to_signal_map(action_in_context)

        dialog =
          if signals.dialog do
            """
            Page.once(#{page_alias}, :dialog, fn dialog ->
              IO.puts("Dialog message: \#{Dialog.message(dialog)}")
              Dialog.dismiss(dialog)
            end)
            """
          end

        {popup_alias, this} =
          if signals.popup, do: _page_alias(this, signals.popup["popupPageGuid"]), else: {nil, this}

        download_alias = if signals.download, do: "download#{signals.download["downloadAlias"]}"
        call = _generate_action_call(this, subject, action_in_context)

        # deviation: the callback form of a single wait; with both, the waits as upstream's.
        call =
          case {popup_alias, download_alias} do
            {nil, nil} ->
              call

            {popup_alias, nil} ->
              "#{popup_alias} = Page.expect_popup!(#{page_alias}, fn -> #{call} end)"

            {nil, download_alias} ->
              "#{download_alias} = Page.expect_download!(#{page_alias}, fn -> #{call} end)"

            {popup_alias, download_alias} ->
              """
              #{popup_alias}_promise = Page.wait_for_event(#{page_alias}, :popup)
              #{download_alias}_promise = Page.wait_for_event(#{page_alias}, :download)
              #{call}
              #{popup_alias} = Playwright.Promise.await!(#{popup_alias}_promise)
              #{download_alias} = Playwright.Promise.await!(#{download_alias}_promise)
              """
          end

        {expect, this} =
          if options["generateExpectSignal"] && signals.expect,
            do: generate_action(this, expect_signal_action(action_in_context, signals.expect), options),
            else: {nil, this}

        {[dialog, call, expect] |> Enum.filter(& &1) |> Enum.map_join("\n", &String.trim_trailing/1), this}
    end
  end

  defp _generate_action_call(this, subject, action_in_context) do
    action = action_in_context["action"]
    locator = fn -> _as_locator(this, subject, action["selector"]) end

    case action["name"] do
      "closePage" ->
        "Page.close!(#{subject})"

      "click" ->
        method = if action["clickCount"] == 2, do: "dblclick!", else: "click!"
        "#{locator.()} |> Locator.#{method}(#{format_options(to_click_options_for_source_code(action), false)})"

      "hover" ->
        "#{locator.()} |> Locator.hover!(#{format_options([position: action["position"]], false)})"

      "check" ->
        "#{locator.()} |> Locator.check!()"

      "uncheck" ->
        "#{locator.()} |> Locator.uncheck!()"

      "fill" ->
        "#{locator.()} |> Locator.fill!(#{quote_text(action["text"])})"

      "setInputFiles" ->
        files = action["files"]
        "#{locator.()} |> Locator.set_input_files!(#{literal(if length(files) == 1, do: hd(files), else: files)})"

      "press" ->
        modifiers = Language.to_keyboard_modifiers(action["modifiers"])
        shortcut = Enum.join(modifiers ++ [action["key"]], "+")
        "#{locator.()} |> Locator.press!(#{quote_text(shortcut)})"

      "navigate" ->
        "Page.goto!(#{subject}, #{quote_text(action["url"])})"

      "select" ->
        options = action["options"]
        "#{locator.()} |> Locator.select_option!(#{literal(if length(options) == 1, do: hd(options), else: options)})"

      # deviation: the assertions are code in the script flavour too (upstream comments them out).
      "assertText" ->
        matcher = if action["substring"], do: "to_contain_text!", else: "to_have_text!"
        "Expect.#{matcher}(#{locator.()}, #{quote_text(action["text"])})"

      "assertChecked" ->
        "Expect.#{if action["checked"], do: "to_be_checked!", else: "not_to_be_checked!"}(#{locator.()})"

      "assertVisible" ->
        "Expect.to_be_visible!(#{locator.()})"

      "assertValue" ->
        if action["value"] not in [nil, ""],
          do: "Expect.to_have_value!(#{locator.()}, #{quote_text(action["value"])})",
          else: "Expect.to_be_empty!(#{locator.()})"

      "assertSnapshot" ->
        cond do
          is_binary(action["ariaSnapshot"]) ->
            "Expect.to_match_aria_snapshot!(#{locator.()}, #{quote_multiline(action["ariaSnapshot"])})"

          # deviation: the driver's jsonl target drops the snapshot (`ariaSnapshot: undefined`). A
          # test writes it on its first run; a script gets the assertion as a comment.
          this._isTest ->
            """
            # Codegen's jsonl output has no aria snapshot: the first run writes it and fails once.
            Expect.to_match_aria_snapshot!(#{locator.()})
            """

          true ->
            """
            # Codegen's jsonl output has no aria snapshot: paste it from the Inspector's JavaScript.
            # Expect.to_match_aria_snapshot!(#{locator.()}, "")
            """
        end
    end
  end

  # deviation: the Elixir locator factory starts each chain at `page`; name the page's alias.
  defp _as_locator(_this, subject, selector) do
    String.replace(LocatorGenerators.as_locator("elixir", selector), ~r/\A(Page\.\w+\()page\b/, "\\1#{subject}")
  end

  def generate_header(this, options) do
    if this._isTest, do: generate_test_header(this, options), else: generate_standalone_header(this, options)
  end

  def generate_footer(this, save_storage) do
    if this._isTest, do: generate_test_footer(this, save_storage), else: generate_standalone_footer(this, save_storage)
  end

  def generate_test_header(this, options) do
    use_text = format_context_options(options["contextOptions"] || %{}, options["deviceName"], this._isTest)

    route_from_har =
      case options["contextOptions"] do
        %{"recordHar" => %{"path" => path} = record_har} ->
          url = record_har["urlFilter"]
          ["Page.route_from_har!(page, #{quote_text(path)}#{if url, do: format_options([url: url], true)})"]

        _ ->
          []
      end

    Enum.join(
      [
        "defmodule #{this.module} do",
        "use Playwright.Case, #{use_text}",
        "",
        ~s|test "test", %{page: page} do|
        | route_from_har
      ],
      "\n"
    )
  end

  def generate_test_footer(_this, _save_storage), do: "end\nend"

  def generate_standalone_header(_this, options) do
    # deviation: `headless: false` first, as upstream's `{ headless: false, ...launchOptions }`.
    launch_options = Enum.sort_by(options["launchOptions"] || %{}, fn {key, _} -> key != "headless" end)
    {:object, launch_schema} = Playwright.BrowserType.__options_type__(:launch)
    context_options = format_context_options(options["contextOptions"] || %{}, options["deviceName"], false)

    route_from_har =
      case options["contextOptions"] do
        %{"recordHar" => %{"path" => path}} -> ["BrowserContext.route_from_har!(context, #{quote_text(path)})"]
        _ -> []
      end

    Enum.join(
      [
        "{:ok, _} = Playwright.Supervisor.start_link()",
        "",
        "browser =",
        "  Playwright.instance()",
        "  |> Playwright.#{options["browserName"]}()",
        "  |> BrowserType.launch!(#{keyword_source(launch_options, launch_schema)})",
        "",
        "context = Browser.new_context!(browser#{if context_options != "", do: ", " <> context_options})"
        | route_from_har
      ],
      "\n"
    )
  end

  def generate_standalone_footer(_this, save_storage) do
    storage_state_line =
      if save_storage, do: ["BrowserContext.storage_state!(context, path: #{quote_text(save_storage)})"], else: []

    Enum.join(
      ["", "# ---------------------"] ++
        storage_state_line ++
        ["BrowserContext.close!(context)", "Browser.close!(browser)", "Supervisor.stop(Playwright)"],
      "\n"
    )
  end

  # Options as keyword list source, `key: value, ...`, without the `nil` ones.
  defp format_options(value, has_arguments) do
    keys = for {key, v} <- value, v != nil, do: {key, v}

    if keys == [],
      do: "",
      else:
        if(has_arguments, do: ", ", else: "") <>
          Enum.map_join(keys, ", ", fn {key, v} -> "#{to_snake_case(to_string(key))}: #{option_value(key, v)}" end)
  end

  # The test module's `use Playwright.Case` options (with `async: true`), or the script's
  # `new_context` options.
  defp format_context_options(options, device_name, is_test) do
    {:object, schema} = Playwright.Browser.__options_type__(:new_context)
    device = device_name && Playwright.Isomorphic.DeviceDescriptors.device_descriptors()[device_name]
    # recordHAR is replaced with routeFromHAR in the generated code.
    options = Map.delete(options, "recordHar")
    prefix = if is_test, do: ["async: true"], else: []

    if !device do
      Enum.join(Enum.reject(prefix ++ [keyword_source(Enum.sort(options), schema)], &(&1 == "")), ", ")
    else
      # Filter out all the properties from the device descriptor.
      device = Map.new(device, fn {key, value} -> {Atom.to_string(key), json_term(value)} end)
      serialized_object = keyword_source(Enum.sort(sanitize_device_options(device, options)), schema)
      # The device's options as a keyword list, upstream's `...devices['Pixel 2']`.
      Enum.join(
        if(prefix != [], do: ["[#{Enum.join(prefix, ", ")}]"], else: []) ++
          ["Playwright.device(#{quote_text(device_name)})"] ++
          if(serialized_object != "", do: ["[#{serialized_object}]"], else: []),
        " ++ "
      )
    end
  end

  # prepend, add, newLine, format  -- not ported: the JS code formatter; Code.format_string!/2 formats the code

  # quote  -- ported as quote_text (Kernel.SpecialForms.quote/2)
  defp quote_text(text), do: inspect(text, binaries: :as_strings, printable_limit: :infinity)

  # A `~S` heredoc, which takes the text as is.
  defp quote_multiline(text) do
    if String.contains?(text, "\n") and not String.contains?(text, ~s(""")),
      do: ~s(~S"""\n) <> text <> ~s(\n"""),
      else: quote_text(text)
  end

  # isMultilineString  -- not ported: the JS code formatter's

  # --- Elixir only ------------------------------------------------------------

  @doc """
  The code of the driver's `jsonl` codegen output (a line of the generator options, then one
  per action), formatted.
  """
  def generate_from_jsonl(this, jsonl) do
    [header | lines] = jsonl |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
    # The jsonl target already writes an `assertVisible` line after an action with an `expect`
    # signal when `generateExpectSignal` is on (jsonl.ts): don't expand the signal again.
    header = Map.delete(header, "generateExpectSignal")
    %{text: text} = Language.generate_code(Enum.map(lines, &action_in_context/1), this, header)
    format_code(add_aliases(this, underscore_unused(text)))
  end

  # A jsonl line is the action with its `signals` and `pageGuid` (and `locator`, unused here).
  defp action_in_context(line) do
    {context, action} = Map.split(line, ["signals", "pageGuid", "locator"])
    %{"pageGuid" => context["pageGuid"], "signals" => context["signals"] || [], "action" => action}
  end

  # Click options: the enums are atoms (`:right`, `[:control_or_meta]`).
  defp option_value(:button, value) when not is_binary(value), do: raise(ArgumentError, "click button must be a string")

  defp option_value(key, value) when key in [:button, :modifiers] do
    {:object, schema} = Playwright.Locator.__options_type__(:click)

    case Map.fetch!(schema, key) do
      {_, {:array, type}} -> "[" <> Enum.map_join(value, ", ", &typed_literal(&1, type)) <> "]"
      {_, type} -> typed_literal(value, type)
    end
  end

  defp option_value(_key, value), do: literal(value)

  # JS option keys as the facade's (`ignoreHTTPSErrors: true` is `ignore_https_errors: true`), a
  # string enum as its atom (`colorScheme: "dark"` is `color_scheme: :dark`).
  defp keyword_source(options, schema) do
    keys = Map.new(schema, fn {key, {js_key, type}} -> {to_string(js_key), {key, type}} end)

    Enum.map_join(options, ", ", fn {js_key, value} ->
      case keys[js_key] do
        {key, type} -> "#{key}: #{typed_literal(value, type)}"
        nil -> "#{to_snake_case(js_key)}: #{literal(value)}"
      end
    end)
  end

  defp typed_literal(value, {:enum, values}) when is_binary(value) do
    case Enum.find(values, fn {_atom, v} -> v == value end) do
      {atom, _} -> inspect(atom)
      nil -> literal(value)
    end
  end

  defp typed_literal(value, _type), do: literal(value)

  # Device descriptors have atom keys, nested ones too: compare them as decoded JSON.
  defp json_term(value) when is_map(value), do: Map.new(value, fn {key, v} -> {to_string(key), json_term(v)} end)
  defp json_term(value), do: value

  # A JSON value's source: objects are maps with the JS keys, as the facade takes them.
  defp literal(value) when is_binary(value), do: quote_text(value)
  defp literal(value) when is_list(value), do: "[" <> Enum.map_join(value, ", ", &literal/1) <> "]"
  defp literal(:null), do: ":null"

  defp literal(value) when is_map(value) do
    pairs =
      Enum.map_join(Enum.sort(value), ", ", fn {key, v} ->
        key = to_string(key)

        if Regex.match?(~r/\A[a-z_][a-zA-Z0-9_]*\z/, key),
          do: "#{key}: #{literal(v)}",
          else: "#{quote_text(key)} => #{literal(v)}"
      end)

    "%{" <> pairs <> "}"
  end

  defp literal(value), do: inspect(value)

  # A popup or download nothing uses later is bound as `_page1`, or the compiler warns.
  defp underscore_unused(text) do
    ~r/^(page\d+|download\d*) = /m
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.reduce(text, fn [name], text ->
      if length(Regex.scan(~r/(?<![\w.:])#{name}(?!\w)/, text)) == 1,
        do: String.replace(text, ~r/^#{name} = /m, "_#{name} = "),
        else: text
    end)
  end

  # The `alias` lines of the modules the code uses, but those `Playwright.Case` aliases in a test.
  @aliased ~w(Browser BrowserContext BrowserType Dialog Expect FrameLocator Locator Page)
  @case_aliases ~w(Browser BrowserContext Expect Keyboard Locator Mouse Page Test)
  defp add_aliases(this, text) do
    used = for module <- @aliased, Regex.match?(~r/(?<![\w.])#{module}\./, text), do: module
    used = if this._isTest, do: used -- @case_aliases, else: used

    cond do
      used == [] -> text
      this._isTest -> String.replace(text, ~r/^(use Playwright\.Case.*)$/m, "\\1\n#{alias_line(used)}", global: false)
      true -> alias_line(used) <> "\n\n" <> text
    end
  end

  defp alias_line([module]), do: "alias Playwright.#{module}"
  defp alias_line(modules), do: "alias Playwright.{#{Enum.join(modules, ", ")}}"

  defp format_code(text), do: IO.iodata_to_binary([Code.format_string!(text), "\n"])
end
