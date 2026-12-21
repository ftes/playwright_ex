# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Isomorphic.StringUtils do
  @upstream "packages/isomorphic/stringUtils.ts"
  @moduledoc """
  Port of `#{@upstream}`: the selector escaping that locators need, the case helpers of the
  locator generators and `normalize_white_space/1`. `RegExp` is a `Regex` or a
  `Playwright.RegExp`; `String(re)` is `/source/flags` as in JS.
  """

  alias Playwright.RegExp

  # JS `\s` and `trim()`, the same set (WhiteSpace and LineTerminator). PCRE's `\s` differs: it
  # also matches U+0085 and misses U+FEFF.
  @js_white_space RegExp.__js_space_class__()

  @doc false
  # Elixir only: String.prototype.trim() uses the same whitespace as JS \s.
  # Try the end anchor only from the start of each run, not at every space.
  def js_trim(text) do
    String.replace(text, ~r/\A#{@js_white_space}+|(?<!#{@js_white_space})#{@js_white_space}+\z/u, "")
  end

  def escape_with_quotes(text, char \\ "'") do
    stringified = js_quote(text)
    escaped_text = stringified |> String.slice(1..-2//1) |> String.replace(~S(\"), ~S("))

    case char do
      "'" -> char <> String.replace(escaped_text, "'", "\\'") <> char
      "\"" -> char <> String.replace(escaped_text, "\"", "\\\"") <> char
      "`" -> char <> String.replace(escaped_text, "`", "\\`") <> char
      _ -> raise "Invalid escape char"
    end
  end

  def escape_template_string(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace("`", "\\`")
    |> String.replace("${", "\\${")
  end

  # isString  -- ported as is_binary/1

  # charAt(0) uppercases only the first UTF-16 unit, a lone high surrogate for astral characters.
  def to_title_case(<<first::utf8, rest::binary>>) when first <= 0xFFFF, do: String.upcase(<<first::utf8>>) <> rest
  def to_title_case(name), do: name

  def to_snake_case(name) do
    # E.g. ignoreHTTPSErrors => ignore_https_errors.
    name
    |> String.replace(~r/([a-z0-9])([A-Z])/, "\\1_\\2")
    |> String.replace(~r/([A-Z])([A-Z][a-z])/, "\\1_\\2")
    |> String.downcase()
  end

  # formatObject, formatObjectOrVoid, quoteCSSAttributeValue  -- not ported: JavaScript source for codegen (the Elixir generator writes Elixir terms)
  # let normalizedWhitespaceCache: Map<string, string> | undefined;  -- not ported: an optimization
  # cacheNormalizedWhitespaces  -- not ported: only the injected recorder enables the cache

  def normalize_white_space(text) do
    # let result = normalizedWhitespaceCache?.get(text);  -- not ported

    # Elixir only: skip regex compilation and replacement for normalized printable ASCII.
    if normalized_ascii?(text, true) do
      text
    else
      text
      |> String.replace(~r/[\x{200b}\x{00ad}]/u, "")
      |> js_trim()
      |> String.replace(~r/#{@js_white_space}+/u, " ")

      # normalizedWhitespaceCache?.set(text, result);  -- not ported
    end
  end

  # Elixir only: a space is allowed only between printable non-space bytes.
  defp normalized_ascii?(<<?\s, rest::binary>>, false), do: normalized_ascii?(rest, true)
  defp normalized_ascii?(<<byte, rest::binary>>, _) when byte in 0x21..0x7E, do: normalized_ascii?(rest, false)
  defp normalized_ascii?(<<>>, after_space?), do: not after_space?
  defp normalized_ascii?(_text, _after_space?), do: false

  def normalize_escaped_regex_quotes(source) do
    # This function reverses the effect of escapeRegexForSelector below.
    # Odd number of backslashes followed by the quote -> remove unneeded backslash.
    String.replace(source, ~r/(^|[^\\])(\\\\)*\\(['"`])/, "\\1\\2\\3")
  end

  defp escape_regex_for_selector(re) do
    # Unicode mode does not allow "identity character escapes", so we do not escape and
    # hope that it does not contain quotes and/or >> signs.
    # https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Regular_expressions/Character_escape
    # Upstream to-do: rework RE usages in internal selectors away from literal representation to json, e.g. {source,flags}.
    if String.contains?(RegExp.from_regex(re).flags, ["u", "v"]) do
      regex_to_string(re)
    else
      # Even number of backslashes followed by the quote -> insert a backslash.
      re
      |> regex_to_string()
      |> String.replace(~r/(^|[^\\])(\\\\)*(["'`])/, "\\1\\2\\\\\\3")
      |> String.replace(">>", "\\>\\>")
    end
  end

  def escape_for_text_selector(text, exact) do
    if not is_binary(text),
      do: escape_regex_for_selector(text),
      else: "#{js_quote(text)}#{if exact, do: "s", else: "i"}"
  end

  # Elixir only: JSON.stringify uses lowercase hex. Match escaped backslashes first so
  # literal \u001B stays literal.
  @doc false
  def js_quote(text) when is_binary(text) do
    String.replace(JSON.encode!(text), ~r/\\\\|\\u00[01][A-F]/, &String.downcase(&1, :ascii))
  end

  def escape_for_attribute_selector(value, exact) do
    if not is_binary(value) do
      escape_regex_for_selector(value)
    else
      # Upstream to-do: this should actually be
      #   cssEscape(value).replace(/\\ /g, ' ')
      # However, our attribute selectors do not conform to CSS parsing spec,
      # so we escape them differently.
      ~s("#{value |> String.replace("\\", "\\\\") |> String.replace(~s("), ~s(\\"))}"#{if exact, do: "s", else: "i"})
    end
  end

  def trim_string(input, cap, suffix \\ "") do
    # `input.length <= cap` also implies `[...input].length <= cap`.
    chars = String.codepoints(input)

    if length(chars) > cap do
      suffix_length = div(byte_size(:unicode.characters_to_binary(suffix, :utf8, :utf16)), 2)
      stop = cap - suffix_length
      prefix = if stop < 0, do: Enum.drop(chars, stop), else: Enum.take(chars, stop)
      Enum.join(prefix) <> suffix
    else
      input
    end
  end

  def trim_string_with_ellipsis(input, cap) do
    trim_string(input, cap, "\u2026")
  end

  # truncateDataUrl, escapeRegExp, escapeHTMLAttribute  -- not ported

  def escape_html(s), do: String.replace(s, ~r/[&<]/u, &if(&1 == "&", do: "&amp;", else: "&lt;"))
  # HtmlBuilder, text, openTag, attribute, endOpenTag, closeTag, toString, isSafeName  -- not ported: trace viewer
  # longestCommonSubstring, parseRegex, tomlBasicString, tomlArray, tomlMultilineBasicString  -- not ported

  def strip_ansi_escapes(str) do
    # ansiRegex (not a module attribute: OTP 28 cannot store a compiled regex in one).
    Regex.replace(
      ~r/([\x{1B}\x{9B}][[\]()#?]*(?:(?:(?:[a-zA-Z\d]*(?:;[-a-zA-Z\d\/#&.:=?%@~_]*)*)?\x{07})|(?:(?:\d{0,4}(?:;\d{0,4})*)?[\dA-PR-TZcf-ntqry=><~])))/u,
      str,
      ""
    )
  end

  # String(re): JS escapes `/` in the source (`~r/a\/b/` has the source "a/b").
  defp regex_to_string(re), do: RegExp.to_string(RegExp.from_regex(re))
end
