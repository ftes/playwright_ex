defmodule Mix.Playwright.Flakes do
  @moduledoc """
  Ranks our flaky tests for the nightly `.github/workflows/flaky-nightly.yml`: RWX's counts (Captain's
  flaky tests API) per test and browser, joined with the flakes upstream's CI sees
  (`.github/scripts/upstream-flakes.sql`) and the known ones in PORTING.md.

  A test is its upstream identifier (`AW-005`), or its name without one, on a browser.
  """

  # Over Captain's 7 days. A single failure is as likely the runner.
  @min_count 2
  # A known flake counts as risen from this many flakes, at this multiple of its rate a week ago.
  @risen_count 5
  @risen_factor 3

  @id ~r/\b[A-Z]{2}-\d{3}\b/
  @browsers ~w(chromium firefox webkit)

  @doc "The Captain suites `.rwx/ci.yml` defines: `%{suite => %{browser, task}}`. Others are experiments."
  def suites(ci_yml) do
    for block <- String.split(ci_yml, ~r/^  - key: /m),
        [_, suite, browser] <- [Regex.run(~r/CAPTAIN_SUITE_ID: ([\w-]+), BROWSER: (\w+)/, block)],
        into: %{} do
      [task | _] = String.split(block, "\n", parts: 2)
      {suite, %{browser: browser, task: task}}
    end
  end

  @doc """
  The `{id, browser}`s of the entries under PORTING.md's "Upstream issues to re-check" that name them
  after the title: `- **Title** (AW-005, NE-017, WebKit): ...`.
  """
  def known(porting) do
    [_, section] = String.split(porting, "### Upstream issues to re-check", parts: 2)

    for entry <- section |> String.split(~r/^- /m) |> tl(),
        [_, names] <- [Regex.run(~r/\A\*\*.+?\*\*\s+\(([^)]*)\)/s, entry)],
        [id] <- Regex.scan(@id, names),
        browser <- @browsers,
        String.contains?(String.downcase(names), browser),
        into: MapSet.new(),
        do: {id, browser}
  end

  @doc """
  The flaky tests, the most frequent first. `counts` is `%{suite => the API's results}`, `runs` the
  number of CI runs in the same 7 days, `previous` this function's result a week ago (decoded JSON):
  a rate rises only against our own history, as upstream's is measured under other conditions,
  `upstream` the query's rows, or `nil` without them.

  `status`: `new` and `risen` are worth a look; `known` is in PORTING.md, `rare` below the threshold.
  """
  def rank(counts, suites, known, upstream, runs, previous) do
    upstream = Map.new(upstream || [], &{{&1["id"], &1["browser"]}, &1})
    before = previous && Map.new(previous, &{{&1["test"], &1["browser"]}, &1["rate"]})

    results =
      for {suite, results} <- counts, %{browser: browser, task: task} <- [suites[suite]], result <- results do
        {{test(result["name"]), browser}, task, result}
      end

    results
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {{test, browser} = key, group} ->
      count = group |> Enum.map(fn {_, _, result} -> result["flake_occurrence_count"] end) |> Enum.sum()
      rate = count / max(runs, 1)
      {_, _, %{"name" => name, "file" => file}} = hd(group)

      %{
        test: test,
        browser: browser,
        name: name,
        file: Path.join("test", file),
        count: count,
        rate: rate,
        tasks:
          group |> Enum.filter(&(elem(&1, 2)["flake_occurrence_count"] > 0)) |> Enum.map(&elem(&1, 1)) |> Enum.uniq(),
        status: status(count, rate, MapSet.member?(known, key), before && Map.get(before, key, 0)),
        upstream: upstream[key],
        evidence: evidence(upstream[key])
      }
    end)
    |> Enum.filter(&(&1.count > 0))
    |> Enum.sort_by(&{-&1.count, &1.test, &1.browser})
  end

  defp test(name) do
    case Regex.run(@id, name) do
      [id] -> id
      nil -> name
    end
  end

  defp status(count, rate, true, before) when is_number(before) and count >= @risen_count do
    if rate >= @risen_factor * before, do: "risen", else: "known"
  end

  defp status(_, _, true, _), do: "known"
  defp status(count, _, false, _) when count >= @min_count, do: "new"
  defp status(_, _, false, _), do: "rare"

  # What a PORTING.md entry cites, with the conditions: a rate compares only with one measured alike.
  defp evidence(nil), do: nil

  defp evidence(row) do
    "flaky in #{row["flaky"]} of #{row["runs"]} runs in upstream's CI, #{row["from"]} to #{row["to"]} (its branches, not our " <>
      "pin; any OS; workers shared between tests), last https://github.com/microsoft/playwright/actions/runs/#{row["last_run"]}"
  end

  @doc "The ranking as Markdown, for the job summary."
  def summary(ranking, known, upstream) do
    rows =
      for flake <- ranking do
        seen = if flake.upstream, do: "#{flake.upstream["flaky"]}/#{flake.upstream["runs"]}", else: "-"
        "| #{escape(flake.test)} | #{flake.browser} | #{flake.count} | #{flake.status} | #{seen} |\n"
      end

    seen = MapSet.new(upstream || [], &{&1["id"], &1["browser"]})
    quiet = for key <- known, not MapSet.member?(seen, key), do: key |> Tuple.to_list() |> Enum.join(" ")

    [
      "## Flaky tests\n\n",
      if(ranking == [],
        do: "None in the last 7 days.\n",
        else: "| Test | Browser | Flakes (7 days) | Status | Upstream's CI |\n|---|---|---|---|---|\n"
      ),
      rows,
      cond do
        upstream == nil -> "\nUpstream's test results were unavailable.\n"
        quiet == [] -> ""
        true -> "\nKnown, but not flaky in upstream's CI now: #{quiet |> Enum.sort() |> Enum.join(", ")}.\n"
      end
    ]
    |> IO.iodata_to_binary()
  end

  defp escape(text), do: text |> String.replace(~r/[|<>`\[\]\n]/, " ") |> String.slice(0, 120)
end
