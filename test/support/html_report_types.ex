defmodule Playwright.HTMLReportTypes do
  @moduledoc false
  # The object types of upstream's `packages/html-reporter/src/types.d.ts`, the JSON the HTML
  # report's app reads, parsed from the TypeScript (`parse/1`), and a check of a decoded JSON
  # value against one of them (`assert_shape/3`): its keys exactly the type's, its required ones
  # present, recursively. A version bump that changes the report's types fails it.
  #
  # The parser takes the file's forms: `export type X = { a: T; b?: T };`, `Omit<Y, 'k'> & { ... }`,
  # inline object types (`{ name: string, path?: string }[]`), arrays, unions of string literals
  # and the primitives. `@playwright/test`'s `Metadata` (any object) and `TestAnnotation` are
  # given here.

  import ExUnit.Assertions

  @external %{
    "Metadata" => :any_object,
    "TestAnnotation" =>
      {:object,
       %{
         "type" => {true, "string"},
         "description" => {false, "string"},
         "location" => {false, "Location"}
       }}
  }

  @doc "The object types of the file at `path`: `%{name => {:object, %{field => {required?, type}}}}`."
  def parse(path) do
    source =
      path
      |> File.read!()
      |> String.replace(~r{/\*.*?\*/}s, "")
      |> String.replace(~r{//[^\n]*}, "")

    for [_, name, rest] <- Regex.scan(~r/export type (\w+) = (.*?)(?=\nexport |\z)/s, source),
        into: @external,
        do: {name, parse_type(rest |> String.trim() |> String.trim_trailing(";"))}
  end

  defp parse_type(text) do
    text = String.trim(text)

    cond do
      match = Regex.run(~r/\AOmit<(\w+),\s*'(\w+)'>\s*&\s*(\{.*\})\z/s, text) ->
        [_, base, omitted, object] = match
        {:omit, base, omitted, parse_type(object)}

      String.ends_with?(text, "[]") ->
        {:array, parse_type(String.trim_trailing(text, "[]"))}

      String.starts_with?(text, "{") and String.ends_with?(text, "}") ->
        fields =
          text
          |> String.slice(1..-2//1)
          |> split_top_level()
          |> Enum.reject(&(String.trim(&1) == ""))
          |> Map.new(fn field ->
            [_, name, optional, type] = Regex.run(~r/\A\s*(\w+)(\??):\s*(.*)\z/s, field)
            {name, {optional == "", parse_type(type)}}
          end)

        {:object, fields}

      String.contains?(text, "|") ->
        {:enum, text |> String.split("|") |> Enum.map(&(&1 |> String.trim() |> String.trim("'")))}

      true ->
        text
    end
  end

  # `a: T; b: { c: U, d: V }[]; e: W` split at the `;` and `,` outside braces.
  defp split_top_level(text) do
    {parts, current, _depth} =
      text
      |> String.graphemes()
      |> Enum.reduce({[], "", 0}, fn
        char, {parts, current, depth} when char in ["{", "<"] -> {parts, current <> char, depth + 1}
        char, {parts, current, depth} when char in ["}", ">"] -> {parts, current <> char, depth - 1}
        char, {parts, current, 0} when char in [";", ","] -> {[current | parts], "", 0}
        char, {parts, current, depth} -> {parts, current <> char, depth}
      end)

    Enum.reverse([current | parts])
  end

  @doc "Asserts that `value` (decoded JSON) has the shape of the type `name` of `types`."
  def assert_shape(types, name, value), do: check(types, name, value, name)

  defp check(_types, :any_object, value, path), do: assert(is_map(value), "#{path}: expected an object")

  defp check(_types, "string", value, path),
    do: assert(is_binary(value), "#{path}: expected a string, got #{inspect(value)}")

  defp check(_types, "number", value, path),
    do: assert(is_number(value), "#{path}: expected a number, got #{inspect(value)}")

  defp check(_types, "boolean", value, path),
    do: assert(is_boolean(value), "#{path}: expected a boolean, got #{inspect(value)}")

  defp check(_types, {:enum, values}, value, path),
    do: assert(value in values, "#{path}: expected one of #{inspect(values)}, got #{inspect(value)}")

  defp check(types, {:array, type}, value, path) do
    assert is_list(value), "#{path}: expected an array, got #{inspect(value)}"
    value |> Enum.with_index() |> Enum.each(fn {item, i} -> check(types, type, item, "#{path}[#{i}]") end)
  end

  defp check(types, {:omit, base, omitted, {:object, extra}}, value, path) do
    {:object, fields} = Map.fetch!(types, base)
    check(types, {:object, fields |> Map.delete(omitted) |> Map.merge(extra)}, value, path)
  end

  defp check(types, {:object, fields}, value, path) do
    assert is_map(value), "#{path}: expected an object, got #{inspect(value)}"
    unknown = Map.keys(value) -- Map.keys(fields)
    assert unknown == [], "#{path}: keys not in upstream's type: #{inspect(unknown)}"

    for {field, {required?, type}} <- fields do
      case Map.fetch(value, field) do
        {:ok, field_value} -> check(types, type, field_value, "#{path}.#{field}")
        :error -> refute required?, "#{path}: missing the required key #{field}"
      end
    end

    :ok
  end

  defp check(types, name, value, path) when is_binary(name) do
    case Map.fetch(types, name) do
      {:ok, type} -> check(types, type, value, path)
      :error -> flunk("#{path}: unknown type #{name} in upstream's types.d.ts")
    end
  end
end
