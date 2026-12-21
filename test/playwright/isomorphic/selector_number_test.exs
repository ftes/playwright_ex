defmodule Playwright.Isomorphic.SelectorNumberTest do
  use ExUnit.Case, async: true

  alias Playwright.Isomorphic.{LocatorGenerators, SelectorParser}

  test "an apostrophe inside unquoted text does not hide a frame boundary after a BOM" do
    selector = "\uFEFFtext=don't >> internal:control=enter-frame >> div"
    assert %{chunks: [_, _]} = SelectorParser.split_selector_by_frame(selector)
  end

  test "attribute identifiers skip a leading BOM but retain next-line in either mode" do
    for allow <- [false, true] do
      parsed = SelectorParser.parse_attribute_selector("\uFEFFItem[\uFEFFa=\uFEFFtrue]", allow)
      assert %{name: "Item", attributes: [%{name: "a", value: true}]} = parsed
      assert SelectorParser.parse_attribute_selector("\u0085Item", allow).name == "\u0085Item"
    end
  end

  test "radix integers round to the nearest binary64 value, ties to even" do
    for {prefix, base} <- [{"0x", 16}, {"0o", 8}, {"0b", 2}] do
      assert attribute(prefix <> Integer.to_string(9_007_199_254_740_993, base)) === 9_007_199_254_740_992
      assert attribute(prefix <> Integer.to_string(9_007_199_254_740_995, base)) === 9_007_199_254_740_996
    end

    assert attribute("0xde0b6b3a7640064") === 1_000_000_000_000_000_128
  end

  test "radix overflow depends on significant digits" do
    assert attribute("0x" <> String.duplicate("f", 256)) == :infinity
    assert attribute("0b1" <> String.duplicate("0", 1024)) == :infinity
    assert attribute("0b" <> String.duplicate("0", 1024) <> "1") === 1
  end

  test "decimal overflow keeps its sign" do
    assert attribute("1e309") == :infinity
    assert attribute("-1e309") == :neg_infinity
  end

  test "negative zero survives conversion but renders as zero in a locator" do
    assert attribute("-0") === -0.0
    assert attribute("-1e-999") === -0.0
    assert attribute("0") === 0

    assert LocatorGenerators.as_locator("elixir", "internal:role=heading[level=-0]") ==
             "Page.get_by_role(page, :heading, level: 0)"

    assert LocatorGenerators.as_locator("jsonl", "internal:role=heading[level=-0]") =~ ~s("value":0)
  end

  defp attribute(value) do
    %{attributes: [attr]} = SelectorParser.parse_attribute_selector("[a=#{value}]", false)
    attr.value
  end
end
