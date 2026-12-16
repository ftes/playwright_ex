defmodule Playwright.Isomorphic.SelectorParserTest do
  use ExUnit.Case, async: true
  use ExFuzz

  alias Playwright.Isomorphic.{LocatorUtils, SelectorParser}

  fuzz "quoted attribute values survive selector parsing",
       value <- string(),
       exact <- boolean(),
       seeds: [{"", false}, {"a\\\" >> b", true}, {"🦊\n][name=", false}] do
    title = LocatorUtils.get_by_title_selector(value, %{exact: exact})
    selector = SelectorParser.parse_selector(title <> " >> nth=0")

    assert [%{name: "internal:attr", body: body}, %{name: "nth", body: "0"}] = selector.parts

    assert %{attributes: [%{name: "title", op: "=", value: ^value, caseSensitive: ^exact}]} =
             SelectorParser.parse_attribute_selector(body, true)
  end
end
