defmodule Mix.Tasks.Playwright.Flakes do
  @shortdoc "Ranks our flaky tests against the flakes known upstream"
  @moduledoc """
  Usage: `mix playwright.flakes DIR`

  Reads what `.github/workflows/flaky-nightly.yml` fetched into `DIR` (`counts/<suite>.json`, `runs.json`,
  and where available `upstream.json` and `previous/ranking.json`), writes `DIR/ranking.json`, and
  prints it as Markdown. See `Mix.Playwright.Flakes`.
  """
  use Mix.Task

  alias Mix.Playwright.Flakes

  @impl Mix.Task
  def run([dir]) do
    counts =
      for path <- Path.wildcard(Path.join(dir, "counts/*.json")),
          into: %{},
          do: {Path.basename(path, ".json"), path |> decode() |> Map.fetch!("results")}

    known = "PORTING.md" |> File.read!() |> Flakes.known()
    suites = ".rwx/ci.yml" |> File.read!() |> Flakes.suites()
    upstream = optional(dir, "upstream.json")
    runs = dir |> Path.join("runs.json") |> decode() |> length()
    ranking = Flakes.rank(counts, suites, known, upstream, runs, optional(dir, "previous/ranking.json"))

    File.write!(Path.join(dir, "ranking.json"), JSON.encode!(ranking))
    Mix.shell().info(Flakes.summary(ranking, known, upstream))
  end

  def run(_), do: Mix.raise("Usage: mix playwright.flakes DIR")

  defp optional(dir, name) do
    path = Path.join(dir, name)
    if File.exists?(path), do: decode(path)
  end

  defp decode(path), do: path |> File.read!() |> JSON.decode!()
end
