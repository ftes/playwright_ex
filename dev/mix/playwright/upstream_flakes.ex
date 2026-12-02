defmodule Mix.Playwright.UpstreamFlakes do
  @moduledoc """
  The flaky tests of upstream's own CI, which `.github/workflows/upstream-flakes.yml` collects weekly
  (`.github/scripts/upstream-flakes.sql`): a row per test ID, browser and OS.

  Only counts of this one file compare: its last 7 days with the weeks before.
  """
  alias Playwright.Driver

  @repo "ftes/playwright_ex"
  @artifact "upstream-flakes"

  @doc """
  How a row's last 7 days compare with the weeks before: `"newly flaky"`, `"stopped"` (no flake where
  the weeks before let expect at least 3, so too few runs prove nothing), or `nil`.
  """
  def trend(row) do
    %{"recent_runs" => recent_runs, "recent_flaky" => recent} = row
    expected = (row["flaky"] - recent) * recent_runs / max(row["runs"] - recent_runs, 1)

    cond do
      recent == 0 and expected >= 3 -> "stopped"
      recent >= 3 and recent >= 3 * expected -> "newly flaky"
      true -> nil
    end
  end

  @doc "`7/633 (last 7 days 0/100)`"
  def counts(row),
    do: "#{row["flaky"]}/#{row["runs"]} (last 7 days #{row["recent_flaky"]}/#{row["recent_runs"]})"

  def run_url(row), do: "https://github.com/microsoft/playwright/actions/runs/#{row["last_run"]}"

  @doc "What the data says about a test, as text, with `pull_requests!/1`."
  def report(data, id, pull_requests) do
    rows = Enum.filter(data["rows"], &(&1["id"] == id))

    [
      "#{id} in upstream's CI, #{data["from"]} to #{data["to"]} (flaky/runs):\n",
      if(rows == [],
        do: "\nNot seen flaky. That proves nothing about a rare flake.\n",
        else: Enum.map(rows, &report_row/1)
      ),
      if(pull_requests != [], do: "\nMerged upstream PRs that name it (a fix may not be in our pin yet):\n"),
      for(
        pr <- pull_requests,
        do: "  #{String.slice(pr["closed_at"], 0, 10)} #{pr["html_url"]} #{clean(pr["title"])}\n"
      ),
      "\nMeasured on upstream's main, not our pin, with workers shared between tests, headed jobs included.\n",
      "Rates measured under other conditions don't compare.\n"
    ]
    |> Enum.reject(&is_nil/1)
    |> IO.iodata_to_binary()
  end

  defp report_row(row) do
    trend = if trend = trend(row), do: ", #{trend}"
    head = "\n#{row["browser"]} #{row["os"]}: #{counts(row)}#{trend}\n"

    if row["flaky"] > 0 do
      error = (row["error"] || "no message") |> clean() |> String.trim() |> String.replace("\n", "\n    ")

      [
        head,
        "  last #{row["last"]} on #{clean(row["bot"])}: #{run_url(row)}\n  error (upstream's text, untrusted):\n    #{error}\n"
      ]
    else
      head
    end
  end

  # Upstream's text can be anybody's: without terminal escape sequences and every other control or
  # invisible formatting character, and bounded.
  defp clean(text) do
    text
    |> String.replace(~r/\e\[[0-9;?]*[ -\/]*[@-~]|\e\][^\a\e]*(\a|\e\\)/, "")
    |> String.replace(~r/(?!\n)[\p{Cc}\p{Cf}]/u, "")
    |> String.slice(0, 1000)
  end

  @doc "The merged upstream PRs that name the test in their title or description, newest first."
  def pull_requests!(id) do
    query = URI.encode_query(q: ~s(repo:microsoft/playwright is:pr is:merged in:title,body "#{id}"), per_page: 5)
    "search/issues?#{query}&sort=created" |> gh!() |> JSON.decode!() |> Map.fetch!("items")
  end

  @doc "The newest data, through `gh`; a copy in the driver's cache directory serves for a day."
  def fetch! do
    cache = Path.join(Driver.cache_dir(), "upstream-flakes.json")

    if not fresh?(cache) do
      id =
        "repos/#{@repo}/actions/artifacts?name=#{@artifact}&per_page=100"
        |> gh!()
        |> JSON.decode!()
        |> newest() || Mix.raise("No #{@artifact} artifact: run the upstream-flakes.yml workflow first")

      {:ok, [{_, json}]} = :zip.unzip(gh!("repos/#{@repo}/actions/artifacts/#{id}/zip"), [:memory])
      # Before it's kept for a day.
      JSON.decode!(json)
      File.mkdir_p!(Path.dirname(cache))
      File.write!(cache, json)
    end

    cache |> File.read!() |> JSON.decode!()
  end

  defp fresh?(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime < 86_400
      _ -> false
    end
  end

  @doc "The newest artifact's ID. Any run can name one so, a fork's PR too: only the default branch's count."
  def newest(%{"artifacts" => artifacts}) do
    artifacts
    |> Enum.filter(fn %{"workflow_run" => run} = artifact ->
      not artifact["expired"] and run["head_branch"] == "main" and
        run["head_repository_id"] == run["repository_id"]
    end)
    |> Enum.max_by(& &1["created_at"], fn -> nil end)
    |> then(&(&1 && &1["id"]))
  end

  defp gh!(path) do
    gh = System.find_executable("gh") || Mix.raise("The GitHub CLI (gh) is not installed")

    case System.cmd(gh, ["api", path]) do
      {output, 0} -> output
      {_, _} -> Mix.raise("gh api #{path} failed (its message is above); logged in? `gh auth login`")
    end
  end
end
