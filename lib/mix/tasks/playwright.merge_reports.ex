defmodule Mix.Tasks.Playwright.MergeReports do
  @shortdoc "Merges blob reports of Playwright.Test.BlobFormatter into one report"
  @moduledoc """
  Usage: `mix playwright.merge_reports DIR [--reporter html,json]`

  Playwright Test's `npx playwright merge-reports`: merges the blob reports
  (`Playwright.Test.BlobFormatter`'s zips) in `DIR`, one per `mix test --partitions` partition,
  into one report of each reporter (`html` by default, as `Playwright.Test.HTMLFormatter` writes
  it, which `mix playwright.show_report` opens; `json`, as `Playwright.Test.JSONFormatter`), with
  the reporters' options of `config :playwright, :test` and `PLAYWRIGHT_*` (`json_output_file`,
  `html_report`). It extracts the blobs into `DIR`, as upstream's.

  Those options are usually in `config/test.exs`, which `mix test` reads: run the task in the
  `test` environment too,

      MIX_ENV=test mix playwright.merge_reports all-blob-reports --reporter html,json

  or make `test` its environment in your `mix.exs`:

      def cli do
        [preferred_envs: ["playwright.merge_reports": :test]]
      end

  In another environment, when `config/test.exs` sets report options that the loaded config
  lacks, the task says so before it merges with the defaults.

  A reporter that raises doesn't stop the others; the task then exits with status 1, as
  upstream's.

  The blobs must come from the same test directory (`test/`): a merge config file (upstream's
  `-c`, which forces it) is not ported, nor reading version 1 blobs.
  """
  use Mix.Task

  # The report options of `config :playwright, :test` the task reads.
  @report_keys [:json_output_file, :html_report]

  @impl true
  def run(argv) do
    {opts, args} = OptionParser.parse!(argv, strict: [reporter: :keep])

    dir =
      case args do
        [dir] -> dir
        _ -> Mix.raise("Usage: mix playwright.merge_reports DIR [--reporter html,json]")
      end

    if !File.dir?(dir), do: Mix.raise("Directory does not exist: #{dir}")
    dir = Path.expand(dir)
    # The project's config (`config :playwright, :test`), its reporters' options.
    Mix.Task.run("app.config")

    if hint = env_hint(Mix.env(), File.read("config/test.exs"), Application.get_env(:playwright, :test, [])),
      do: Mix.shell().info(hint)

    reporters =
      case Keyword.get_values(opts, :reporter) do
        [] -> ["html"]
        values -> Enum.flat_map(values, &String.split(&1, ",", trim: true))
      end

    # `gracefullyProcessExitDoNotHang(result === 'failed' ? 1 : 0)`: a reporter raised.
    if Playwright.Test.MergeReports.create_merged_report(dir, reporters) == "failed", do: exit({:shutdown, 1})
  end

  @doc false
  # A hint when the task runs outside `test` while `config/test.exs` (`File.read/1`'s result) sets
  # report options that `config`, the loaded `config :playwright, :test`, lacks; else `nil`.
  def env_hint(:test, _test_exs, _config), do: nil

  def env_hint(env, {:ok, source}, config) do
    keys = for key <- @report_keys, source =~ ~r/\b#{key}\b/, !Keyword.has_key?(config, key), do: key

    if keys != [],
      do:
        "config/test.exs sets #{Enum.map_join(keys, ", ", &inspect/1)}, which the #{env} environment's config " <>
          "doesn't: run MIX_ENV=test mix playwright.merge_reports, or add " <>
          ~s|preferred_envs: ["playwright.merge_reports": :test] to your mix.exs's cli/0|
  end

  def env_hint(_env, _no_test_exs, _config), do: nil
end
