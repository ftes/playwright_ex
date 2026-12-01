# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Isomorphic.Codegen.Language do
  @upstream "packages/isomorphic/codegen/language.ts"
  @moduledoc """
  Port of `#{@upstream}`: the helpers codegen's language generators share. Actions, signals and
  options are decoded JSON (`Playwright.Isomorphic.Codegen.ElixirLanguageGenerator` reads them from
  the driver's `jsonl` target): maps with string keys, in the shapes of `codegen/actions.d.ts`.
  A generator is a struct whose module implements `reset/1`, `generate_header/2`,
  `generate_action/3` (returning the code and the generator, which keeps its page aliases) and
  `generate_footer/2`.
  """

  def generate_code(actions, language_generator, options) do
    language_generator = language_generator.__struct__.reset(language_generator)
    header = language_generator.__struct__.generate_header(language_generator, options)
    footer = language_generator.__struct__.generate_footer(language_generator, options["saveStorage"])

    # deviation: the generator is a value, so each action returns the next one (page aliases).
    {action_texts, _language_generator} =
      Enum.map_reduce(actions, language_generator, &language_generator.__struct__.generate_action(&2, &1, options))

    action_texts = Enum.filter(action_texts, &(&1 != ""))
    text = Enum.join([header | action_texts] ++ [footer], "\n")
    %{header: header, footer: footer, actionTexts: action_texts, text: text}
  end

  def expect_signal_action(action_in_context, signal) do
    %{
      "pageGuid" => action_in_context["pageGuid"],
      "signals" => [],
      "action" => %{
        "name" => "assertVisible",
        "selector" => signal["selector"]
      }
    }
  end

  def sanitize_device_options(device, options) do
    # Filter out all the properties from the device descriptor.
    # deviation: compared as terms, not as `JSON.stringify`, whose output depends on key order.
    for {property, value} <- options, device[property] != value, into: %{}, do: {property, value}
  end

  def to_signal_map(action_in_context) do
    Enum.reduce(action_in_context["signals"], %{popup: nil, download: nil, dialog: nil, expect: nil}, fn signal, map ->
      case signal["name"] do
        "popup" -> %{map | popup: signal}
        "download" -> %{map | download: signal}
        "dialog" -> %{map | dialog: signal}
        "expect" -> %{map | expect: signal}
        _ -> map
      end
    end)
  end

  def to_keyboard_modifiers(modifiers) do
    import Bitwise

    [
      if((modifiers &&& 1) != 0, do: "Alt"),
      if((modifiers &&& 2) != 0, do: "ControlOrMeta"),
      if((modifiers &&& 4) != 0, do: "ControlOrMeta"),
      if((modifiers &&& 8) != 0, do: "Shift")
    ]
    |> Enum.filter(& &1)
  end

  def from_keyboard_modifiers(modifiers) do
    import Bitwise

    Enum.reduce(modifiers || [], 0, fn
      "Alt", result -> result ||| 1
      "Control", result -> result ||| 2
      "ControlOrMeta", result -> result ||| 2
      "Meta", result -> result ||| 4
      "Shift", result -> result ||| 8
      _, result -> result
    end)
  end

  # A keyword list in JS insertion order.
  def to_click_options_for_source_code(action) do
    modifiers = to_keyboard_modifiers(action["modifiers"])

    [
      button: if(action["button"] != "left", do: action["button"]),
      modifiers: if(modifiers != [], do: modifiers),
      # Do not render clickCount === 2 for dblclick.
      clickCount: if(action["clickCount"] > 2, do: action["clickCount"]),
      position: action["position"]
    ]
    |> Enum.filter(fn {_key, value} -> value != nil end)
  end
end
