defmodule Playwright.Isomorphic.LocatorDifferentialTest do
  use ExUnit.Case, async: true

  alias Playwright.Differential
  alias Playwright.Frame
  alias Playwright.Isomorphic.LocatorGenerators
  alias Playwright.Locator
  alias Playwright.RegExp

  @moduletag :tmp_dir
  @moduletag :differential
  @languages ~w(javascript python csharp java jsonl)

  test "composed locators produce the same selector and locator code", %{tmp_dir: tmp_dir} do
    values = [
      "",
      "雪😀𐐨á",
      ~S(a'"`\\${name} >> ]),
      "\0\b\t\n\f\r\u0010",
      "\e[31m<&>\e[0m",
      %{"$regexp" => [~S(a/b"c'>>d), "ig"]},
      %{"$regexp" => ["[😀/]", "u"]}
    ]

    inputs = for value <- values, exact <- [false, true], do: ["composedLocators", value, exact, @languages]
    levels = for n <- ~w(-0 0xde0b6b3a7640064), do: ["asLocator", "jsonl", "internal:role=heading[level=#{n}]"]

    Differential.compare(tmp_dir, levels ++ inputs, fn
      ["asLocator", lang, selector] ->
        LocatorGenerators.as_locator(lang, selector)

      [_, value, exact, languages] ->
        text = decode(value)
        main = Frame.locator(%Frame{}, "main")
        label = Frame.get_by_label(%Frame{}, text, exact: exact)

        locators = [
          main |> Locator.get_by_test_id(text) |> Locator.get_by_text(text, exact: exact) |> Locator.first(),
          main |> Locator.get_by_title(text) |> Locator.get_by_alt_text(text, exact: exact) |> Locator.last(),
          main |> Locator.filter(has: label, visible: false) |> Locator.get_by_placeholder(text, exact: exact),
          main |> Locator.filter(has_not_text: text, has_not: label) |> Locator.nth(2),
          main |> Locator.and_(label) |> Locator.or_(Frame.get_by_text(%Frame{}, text)),
          Locator.get_by_role(main, :button, name: text, exact: exact, disabled: false, include_hidden: true),
          Locator.get_by_role(main, :heading, description: text, level: 2, exact: exact)
        ]

        for %{_selector: selector} <- locators do
          [selector | Enum.map(languages, &LocatorGenerators.as_locator(&1, selector))]
        end
    end)
  end

  defp decode(%{"$regexp" => [source, flags]}), do: RegExp.new(source, flags)
  defp decode(text), do: text
end
