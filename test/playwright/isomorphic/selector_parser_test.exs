defmodule Playwright.Isomorphic.SelectorParserTest do
  use ExUnit.Case, async: true

  alias Playwright.Differential
  alias Playwright.Isomorphic.SelectorParser

  @moduletag :tmp_dir
  @moduletag :differential

  test "split frames and stringify each chunk with and without explicit engines", %{tmp_dir: dir} do
    frame = "internal:control=enter-frame"
    any = "internal:control=any-frame"
    parts = ["div", "css:light=a", "//button", "..", ~s("a >> b"), ~S(text=a\>>b), "*text=雪", "internal:role=button"]
    chains = for a <- parts, b <- parts, join <- [">>", " >> #{frame} >> "], do: a <> join <> b

    edges = [
      frame,
      any,
      "#{any} >> div",
      "div >> #{any}",
      "div >> #{frame}",
      "div >> #{frame} >> #{frame} >> a",
      "\uFEFFtext\uFEFF=foo\u0085",
      "\uFEFFtext=don't >> #{frame} >> div",
      "text\uFEFF=don't >> #{frame} >> div",
      "text=x\u2028don't >> #{frame} >> div",
      "div >> \uFEFFtext=bar\uFEFF",
      ~s(internal:has="div"),
      "div >> near=123",
      ~s(div >> near="span",5),
      ~s(iframe >> #{frame} >> div >> internal:has="iframe >> #{frame} >> *text=foo"),
      "css=["
    ]

    # The port leaves CSS validation to the driver.
    invalid = %{
      js: %{"rejected" => ~s(Unexpected token "" while parsing css selector "[". Did you mean to CSS.escape it?)},
      elixir: %{"returned" => [false, [["[", "css=["]]]}
    }

    inputs = for text <- parts ++ chains ++ edges, do: ["frames", text]

    Differential.compare(
      dir,
      inputs,
      fn [_, text] ->
        %{anyFrame: any_frame, chunks: chunks} = SelectorParser.split_selector_by_frame(text)
        [any_frame, for(c <- chunks, do: for(force <- [false, true], do: SelectorParser.stringify_selector(c, force)))]
      end,
      %{["frames", "css=["] => invalid}
    )
  end

  # Rendering a locator loses rejection details and never uses the numeric mode.
  test "attribute values, paths and exact rejections in both modes", %{tmp_dir: dir} do
    # Includes examples from tests/library/component-parser.spec.ts (PS-038..049).
    examples = [
      ~s([foo="]"]),
      ~s(BookItem ['name' ] [ foo."bar".baz ]),
      ~S(BookItem['jake\'s' = 10]),
      ~S(ColorButton[color=  / \/ [/]/  ]),
      "[привет=true]",
      "[yay=and😀more]",
      "foo[.bar=10]",
      "foo[bar = 10 [baz=20]",
      "[foo=10 s]",
      "[foo=/bar//]",
      "",
      " ",
      "[]",
      "['']",
      "[😀=x!]",
      "[a=/(/]",
      "[a=0xde0b6b3a7640064]",
      "\uFEFFItem",
      "\u0085Item"
    ]

    values =
      ~w(true false foo and😀more 0 -0 -1e-400 +10 -12.3 .5 1. 1e-3 0xff 0o10 0b11 Infinity -Infinity 1e309 NaN 1e+ 1_0) ++
        ["", ~S('a\'b'), ~S("a\\b" i), ~S("a\"b"S), "''I", "'雪]'s", "/red/ig", "//", "/x/uv", "/x/ii", "/[/", "'x\\"]

    combinations =
      for op <- ~w(= *= ^= $= |= ~= != ==), v <- values, s <- ["", " \t\n"], do: "Item[#{s}a.b#{s}#{op}#{s}#{v}#{s}]"

    numbers =
      for {p, b} <- [{"0x", 16}, {"0o", 8}, {"0b", 2}],
          power <- [53, 54, 64, 100, 1024],
          offset <- [-1, 0, 1, 2, 3, 5],
          do: "[a=#{p}#{Integer.to_string(2 ** power + offset, b)}]"

    inputs =
      for text <- examples ++ combinations ++ numbers,
          allow <- [false, true],
          do: ["parseAttributeSelector", text, allow]

    # RegExp.new/2 leaves source validation to the driver.
    attr = %{
      "name" => "a",
      "jsonPath" => ["a"],
      "op" => "=",
      "value" => %{"regexp" => ["(", ""]},
      "caseSensitive" => true
    }

    invalid = %{
      js: %{"rejected" => "Error while parsing selector `[a=/(/]`: Invalid regular expression: /(/: Unterminated group"},
      elixir: %{"returned" => %{"name" => "", "attributes" => [attr]}}
    }

    known = for allow <- [false, true], into: %{}, do: {["parseAttributeSelector", "[a=/(/]", allow], invalid}

    Differential.compare(
      dir,
      inputs,
      fn [_, text, allow] -> SelectorParser.parse_attribute_selector(text, allow) end,
      known
    )
  end
end
