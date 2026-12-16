defmodule Playwright.Differential do
  @moduledoc false

  import ExUnit.Assertions

  alias Playwright.Isomorphic.CssParser.InvalidSelectorError
  alias Playwright.RegExp

  def compare(tmp_dir, inputs, run, known \\ %{}) do
    {node, [cli]} = Playwright.Driver.ensure_installed()
    bundle = Path.expand("lib/coreBundle.js", Path.dirname(cli))
    packages = Path.expand("packages", Playwright.Upstream.ensure!())
    path = Path.join(tmp_dir, "inputs.json")
    File.write!(path, JSON.encode!(inputs))
    {output, 0} = System.cmd(Path.expand(node), [Path.join(__DIR__, "differential.cjs"), bundle, packages, path])
    results = JSON.decode!(output)
    assert length(results) == length(inputs)

    differences =
      for {input, js} <- Enum.zip(inputs, results), elixir = result(run, input), js != elixir, into: %{} do
        {input, %{js: js, elixir: elixir}}
      end

    for input <- Enum.uniq(Map.keys(differences) ++ Map.keys(known)) do
      assert Map.take(differences, [input]) == Map.take(known, [input])
    end
  end

  defp result(run, input) do
    %{"returned" => normalize(run.(input))}
  rescue
    e in InvalidSelectorError -> %{"rejected" => Exception.message(e)}
  end

  defp normalize(%RegExp{source: source, flags: flags}), do: %{"regexp" => [source, flags]}
  defp normalize(:infinity), do: %{"js" => "Infinity"}
  defp normalize(:neg_infinity), do: %{"js" => "-Infinity"}
  defp normalize(:nan), do: %{"js" => "NaN"}
  defp normalize(-0.0), do: %{"js" => "-0"}
  defp normalize(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), normalize(v)} end)
  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)
  defp normalize(value), do: value
end
