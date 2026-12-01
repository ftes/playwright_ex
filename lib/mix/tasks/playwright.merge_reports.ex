defmodule Mix.Tasks.Playwright.MergeReports do
  @shortdoc "Merges the reports of mix test --partitions runs into one HTML or JSON report"
  @moduledoc """
  Usage: `mix playwright.merge_reports DIR [--reporter html,json]`

  Merges the zips of `Playwright.Test.PartitionFormatter` in `DIR` into one report of the suite,
  written as `Playwright.Test.HTMLFormatter` (`--reporter html`, the default) and
  `Playwright.Test.JSONFormatter` (`--reporter json`) write theirs, with their options. Elixir
  only. See [Partitioned runs](test-artifacts.md#partitioned-runs).
  """
  use Mix.Task

  @impl true
  def run(argv) do
    {opts, args} = OptionParser.parse!(argv, strict: [reporter: :string])
    reporters = String.split(opts[:reporter] || "html", ",", trim: true)

    case {args, reporters -- ["html", "json"]} do
      {[dir], []} ->
        Mix.Task.run("app.config")
        Mix.ensure_application!(:inets)

        try do
          Playwright.Test.PartitionFormatter.merge!(dir, reporters)
        rescue
          error in RuntimeError -> Mix.raise(error.message)
        end

      _ ->
        Mix.raise("Usage: mix playwright.merge_reports DIR [--reporter html,json]")
    end
  end
end
