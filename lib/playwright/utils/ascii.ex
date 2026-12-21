# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Utils.Ascii do
  @upstream "packages/utils/ascii.ts"
  @moduledoc "Port of `#{@upstream}`."

  alias Playwright.Client.ClientHelper

  # export function wrapInASCIIBox  -- not ported: CLI output

  @doc false
  # `\uXXXX` for each UTF-16 code unit from U+007F (HTTP headers are ASCII only, not UTF-8).
  def json_stringify_force_ascii(object) do
    for <<c::utf8 <- ClientHelper.json_stringify(object)>>, into: "" do
      cond do
        c < 0x7F ->
          <<c>>

        c <= 0xFFFF ->
          unicode_escape(c)

        true ->
          unicode_escape(0xD800 + Bitwise.bsr(c - 0x10000, 10)) <>
            unicode_escape(0xDC00 + Bitwise.band(c - 0x10000, 0x3FF))
      end
    end
  end

  defp unicode_escape(unit), do: "\\u" <> String.pad_leading(Integer.to_string(unit, 16) |> String.downcase(), 4, "0")
end
