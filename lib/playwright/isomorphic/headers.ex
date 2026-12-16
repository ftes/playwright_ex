# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Isomorphic.Headers do
  @upstream "packages/isomorphic/headers.ts"
  @moduledoc """
  Port of `#{@upstream}`. A `HeadersObject` is a map with string keys, a `HeadersArray` a list
  of `%{name: _, value: _}` maps.
  """

  alias Playwright.Isomorphic.StringUtils

  def headers_object_to_array(headers, separator \\ nil, set_cookie_separator \\ nil) do
    set_cookie_separator = if set_cookie_separator in [nil, ""], do: separator, else: set_cookie_separator

    for {name, values} <- headers, values != nil, name = to_string(name), reduce: [] do
      result ->
        if separator not in [nil, ""] do
          sep = if String.downcase(name) == "set-cookie", do: set_cookie_separator, else: separator
          result ++ for(value <- String.split(values, sep), do: %{name: name, value: StringUtils.js_trim(value)})
        else
          result ++ [%{name: name, value: values}]
        end
    end
  end

  def headers_array_to_object(headers, lower_case) do
    # Assigning a string to __proto__ on a plain JS object creates no own property.
    for %{name: name, value: value} <- headers,
        key = if(lower_case, do: String.downcase(name), else: name),
        key != "__proto__",
        into: %{},
        do: {key, value}
  end

  def split_set_cookie_header(headers) do
    index = Enum.find_index(headers, fn %{name: name} -> String.downcase(name) == "set-cookie" end)

    if index == nil do
      headers
    else
      header = Enum.at(headers, index)
      values = String.split(header.value, "\n")

      if length(values) == 1 do
        headers
      else
        result = Enum.map(values, &%{name: header.name, value: &1})
        Enum.take(headers, index) ++ result ++ Enum.drop(headers, index + 1)
      end
    end
  end
end
