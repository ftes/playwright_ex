defmodule Mix.Tasks.Playwright.Flakes.Rank do
  @shortdoc "Ranks our flaky tests"
  @moduledoc """
  Usage: `mix playwright.flakes.rank DIR`

  Prints the ranking as Markdown and writes it to `DIR/ranking.json` (`Mix.Playwright.Flakes`), from
  Captain's answers in `DIR/<suite>.json`, which `.github/workflows/flake-ranking.yml` fetched. Fails if
  a suite of `.rwx/ci.yml` has none. Without arguments it prints those suites.
  """
  use Mix.Task

  alias Mix.Playwright.Flakes
  alias Mix.Playwright.UpstreamFlakes

  @impl Mix.Task
  def run([]), do: Enum.each(suites(), fn {suite, _} -> Mix.shell().info(suite) end)

  def run([dir]) do
    counts = Map.new(suites(), fn {suite, _} -> {suite, results(Path.join(dir, suite <> ".json"))} end)
    known = "PORTING.md" |> File.read!() |> Flakes.known()
    if known == MapSet.new(), do: Mix.raise("No known flakes found in PORTING.md: has its format changed?")

    upstream = upstream()
    ranking = Flakes.rank(counts, suites(), known, upstream)
    File.write!(Path.join(dir, "ranking.json"), JSON.encode!(ranking))
    Mix.shell().info(Flakes.summary(ranking, known, upstream))
  end

  def run(_), do: Mix.raise("Usage: mix playwright.flakes.rank [DIR]")

  defp suites, do: ".rwx/ci.yml" |> File.read!() |> Flakes.suites()

  defp results(path) do
    case path |> File.read!() |> JSON.decode!() do
      %{"results" => results} when is_list(results) -> results
      other -> Mix.raise("Captain's answer in #{path} has no results: #{inspect(other, limit: 5)}")
    end
  end

  # Only hints: the ranking doesn't need them, and its summary says when they are missing.
  defp upstream do
    UpstreamFlakes.fetch!()
  rescue
    error in Mix.Error ->
      Mix.shell().error(Exception.message(error))
      nil
  end
end
