defmodule Playwright.Isomorphic.StringUtilsTest do
  # Not mirrored from upstream: stringUtils has no unit spec there.
  use ExUnit.Case, async: true

  import Playwright.Isomorphic.StringUtils,
    only: [
      escape_for_text_selector: 2,
      escape_with_quotes: 1,
      normalize_white_space: 1,
      to_title_case: 1,
      trim_string: 3
    ]

  test "JSON escapes use lowercase hex without rewriting literal escapes" do
    text = ~S(\u001B) <> "\e\\\x0F"
    assert escape_with_quotes(text) == ~S('\\u001B\u001b\\\u000f')
    assert escape_for_text_selector(text, true) == ~S("\\u001B\u001b\\\u000f"s)
    selector = "internal:text=" <> escape_for_text_selector(text, true)
    assert Playwright.Isomorphic.LocatorGenerators.as_locator("jsonl", selector) =~ ~S("body":"\\u001B\u001b\\\u000f")
  end

  test "to_title_case/1 uppercases only the first UTF-16 unit" do
    assert to_title_case("𐐨abc") == "𐐨abc"
    assert to_title_case("a\u0345bc") == "A\u0345bc"
    assert to_title_case("ßabc") == "SSabc"
  end

  test "trim_string/3 counts input code points but suffix UTF-16 units" do
    assert trim_string("abcde", 3, "😀") == "a😀"
    assert trim_string("😀bc", 3, "😀") == "😀bc"
    assert trim_string("abcde", 1, "😀") == "abcd😀"
  end

  test "normalize_white_space/1 leaves printable ASCII with single interior spaces unchanged" do
    assert normalize_white_space("! Row 1 name ~") == "! Row 1 name ~"
    assert normalize_white_space(" Row 1 name") == "Row 1 name"
    assert normalize_white_space("Row 1 name ") == "Row 1 name"
    assert normalize_white_space("Row 1  name") == "Row 1 name"
  end

  test "normalize_white_space/1 strips zero-width spaces and soft hyphens" do
    assert normalize_white_space("a\u{200b}b\u{00ad}c") == "abc"
  end

  test "normalize_white_space/1 trims and collapses whitespace runs to one space" do
    assert normalize_white_space("  \t a \n\r\n  b\f\vc  ") == "a b c"
  end

  test "normalize_white_space/1 strips before it trims" do
    assert normalize_white_space(" \u{200b} a  b \u{00ad} ") == "a b"
  end

  test "normalize_white_space/1 uses the whitespace of JS `\\s`" do
    js_white_space = "\u{00a0}\u{1680}\u{2000}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}\u{feff}"
    assert normalize_white_space("#{js_white_space}a#{js_white_space}b#{js_white_space}") == "a b"
    # U+0085 (NEL) is whitespace to PCRE and Unicode, not to JS.
    assert normalize_white_space("\u0085a\u0085 b") == "\u0085a\u0085 b"
  end
end
