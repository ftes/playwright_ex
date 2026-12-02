defmodule Mix.Tasks.Playwright.Flakes do
  @shortdoc "Shows how flaky a test is in upstream's CI"
  @moduledoc """
  Usage: `mix playwright.flakes AW-005`

  Prints how flaky the test is in upstream's own CI, per browser and OS, with the latest error and the
  merged upstream PRs that name it (`Mix.Playwright.UpstreamFlakes`). Needs `gh`, logged in.
  """
  use Mix.Task

  alias Mix.Playwright.UpstreamFlakes

  @usage "Usage: mix playwright.flakes ID, such as AW-005"

  @impl Mix.Task
  def run([id]) do
    if not (id =~ ~r/^[A-Z]{2}-\d{3}$/), do: Mix.raise(@usage)
    data = UpstreamFlakes.fetch!()
    Mix.shell().info(UpstreamFlakes.report(data, id, UpstreamFlakes.pull_requests!(id)))
  end

  def run(_), do: Mix.raise(@usage)
end
