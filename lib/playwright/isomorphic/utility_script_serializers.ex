# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Isomorphic.UtilityScriptSerializers do
  @upstream "packages/isomorphic/utilityScriptSerializers.ts"
  @moduledoc """
  Port of `#{@upstream}`: the client side, `serializeAsCallArgument` (init script arguments
  with exposed functions). Elixir terms map to JS values as in `Playwright.Protocol.Serializers`.

  Deviations: Elixir terms are acyclic, so `ref` is never emitted; there are no typed arrays,
  `ArrayBuffer`s, `Map`s, `Set`s or DOM objects to serialize.
  """
  import Bitwise

  # Name prefix of the page bindings backing the functions passed to evaluate()
  # as arguments. Only functions carrying this prefix serialize as { fn },
  # arbitrary functions are dropped as before.
  def k_function_binding_prefix, do: "__pw_fn_"

  def k_binding_controller_property, do: "__playwright__binding__controller__"

  @max_safe_integer (1 <<< 53) - 1

  # isRegExp, isDate, isURL, isError  -- ported as is_exception/1 and is_struct/2 guards
  # isTypedArray, isArrayBuffer, isMap, isSet, typedArrayToBase64, base64ToTypedArray  -- not ported: no such Elixir terms
  # parseEvaluationResultValue  -- not ported: runs in the page only

  @doc "`handle_serializer` returns `%{h: index}`, `%{fn: name}` or `%{fallThrough: value}`."
  def serialize_as_call_argument(value, handle_serializer, _options \\ %{}) do
    # extendedSerialization  -- not ported: no Map/Set terms
    serialize(value, handle_serializer)
  end

  # Window/Document/Node aliasing  -- not ported: no DOM objects in Elixir
  defp serialize(value, handle_serializer) do
    inner_serialize(value, handle_serializer)
  end

  defp inner_serialize(value, handle_serializer) do
    case handle_serializer.(value) do
      %{fallThrough: value} -> serialize_fall_through(value, handle_serializer)
      result -> result
    end
  end

  defp serialize_fall_through(value, handle_serializer) do
    cond do
      value == nil ->
        %{v: "undefined"}

      value == :null ->
        %{v: "null"}

      value == :nan ->
        %{v: "NaN"}

      value == :infinity ->
        %{v: "Infinity"}

      value == :neg_infinity ->
        %{v: "-Infinity"}

      is_float(value) and value === -0.0 ->
        %{v: "-0"}

      is_boolean(value) ->
        value

      is_integer(value) and abs(value) > @max_safe_integer ->
        %{bi: Integer.to_string(value)}

      is_number(value) ->
        value

      is_binary(value) ->
        value

      is_atom(value) ->
        Atom.to_string(value)

      is_exception(value) ->
        serialize_error(value)

      is_struct(value, DateTime) ->
        %{d: to_json_date(value)}

      is_struct(value, URI) ->
        %{u: URI.to_string(value)}

      Playwright.RegExp.reg_exp?(value) ->
        {p, f} = Playwright.RegExp.to_js(value)
        %{r: %{p: p, f: f}}

      is_list(value) ->
        serialize_array(value, handle_serializer)

      is_map(value) ->
        serialize_object(value, handle_serializer)

      # Functions without a binding (and other terms) are dropped: `undefined`.
      true ->
        %{v: "undefined"}
    end
  end

  defp serialize_error(e) do
    {name, message, stack} =
      case e do
        %{name: name, stack: stack} when is_binary(name) -> {name, Exception.message(e), stack || ""}
        # An exception without a JS name: `new Error()`.
        _ -> {"Error", Exception.message(e), ""}
      end

    stack =
      if String.starts_with?(stack, name <> ": " <> message),
        # v8
        do: stack,
        else: "#{name}: #{message}\n#{stack}"

    %{e: %{n: name, m: message, s: stack}}
  end

  defp serialize_array(value, handle_serializer) do
    ["a" | Enum.map(value, &serialize(&1, handle_serializer))]
  end

  defp serialize_object(value, handle_serializer) do
    map = if is_struct(value), do: Map.from_struct(value), else: value
    ["o" | Enum.flat_map(map, fn {name, item} -> [to_string(name), serialize(item, handle_serializer)] end)]
  end

  # Date.prototype.toJSON: millisecond precision, UTC.
  defp to_json_date(value),
    do: value |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
end
