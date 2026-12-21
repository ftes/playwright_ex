defmodule Mix.Playwright.Flakes do
  @moduledoc """
  Ranks our flaky tests for the nightly `.github/workflows/flake-ranking.yml`: RWX's counts (Captain's
  flaky tests API) per test and browser, joined with the known ones in docs/upstream-issues.md and, as hints,
  upstream's own flakes (`Mix.Playwright.UpstreamFlakes`).

  A test is its upstream identifier (`AW-005`), or its name without one, on a browser.
  """

  alias Mix.Playwright.UpstreamFlakes

  # Over Captain's 7 days. A single failure is as likely the runner.
  @min_count 2

  @id ~r/\b[A-Z]{2}-\d{3}\b/
  @browsers ~w(chromium firefox webkit)

  @doc "The Captain suites `.rwx/ci.yml` defines: `%{suite => %{browser, task}}`. Others are experiments."
  def suites(ci_yml) do
    suites =
      for block <- String.split(ci_yml, ~r/^  - key: /m),
          [_, suite, browser] <- [Regex.run(~r/CAPTAIN_SUITE_ID: ([\w-]+), BROWSER: (\w+)/, block)],
          into: %{} do
        [task | _] = String.split(block, "\n", parts: 2)
        {suite, %{browser: browser, task: task}}
      end

    # A suite this doesn't parse would go missing from the ranking.
    if map_size(suites) == 0 or map_size(suites) != length(Regex.scan(~r/^[^#\n]*CAPTAIN_SUITE_ID:/m, ci_yml)),
      do: raise("Can't parse every CAPTAIN_SUITE_ID in .rwx/ci.yml")

    suites
  end

  @doc """
  The `{id, browser}`s of the entries in `docs/upstream-issues.md` that name them
  after the title: `- **Title** (AW-005, NE-017, WebKit): ...`.
  """
  def known(issues \\ File.read!("docs/upstream-issues.md")) do
    known =
      issues
      |> String.split(~r/^(?=[-*+] )/m, trim: true)
      |> Enum.flat_map(&known_entry/1)
      |> MapSet.new()

    if MapSet.size(known) == 0, do: Mix.raise("No known flakes found in docs/upstream-issues.md")
    known
  end

  defp known_entry(<<bullet, " ", _::binary>> = entry) when bullet in [?-, ?*, ?+] do
    case Regex.run(~r/\A- \*\*.+?\*\*([^:]*):/s, entry) do
      [_, header] -> known_pairs(String.trim(header), entry)
      nil -> invalid_entry(entry)
    end
  end

  defp known_entry(_intro), do: []

  defp known_pairs(header, entry) do
    case Regex.run(~r/\A\((.*)\)\z/s, header) do
      [_, names] ->
        {ids, browsers} = names |> String.split(~r/,\s*/) |> Enum.split_while(&Regex.match?(~r/\A[A-Z]{2}-\d{3}\z/, &1))
        browsers = Enum.map(browsers, &String.downcase/1)
        unless ids != [] and browsers != [] and Enum.all?(browsers, &(&1 in @browsers)), do: invalid_entry(entry)
        for id <- ids, browser <- browsers, do: {id, browser}

      nil ->
        # Other upstream issues have prose after the title, sometimes with IDs in the body.
        if Regex.match?(@id, header), do: invalid_entry(entry)
        []
    end
  end

  @spec invalid_entry(String.t()) :: no_return()
  defp invalid_entry(entry),
    do: Mix.raise("Invalid flake in docs/upstream-issues.md: #{hd(String.split(entry, "\n", parts: 2))}")

  @doc """
  The flaky tests, the most frequent first, after those newly flaky upstream too. `counts` is
  `%{suite => the API's results}`, `upstream` `UpstreamFlakes`' data, or `nil`.

  `status`: `new` is worth a look; `known` is in docs/upstream-issues.md; `rare` is below the threshold.
  """
  def rank(counts, suites, known, upstream) do
    seen = Enum.group_by((upstream || %{"rows" => []})["rows"], &{&1["id"], &1["browser"]})

    results =
      for {suite, results} <- counts,
          %{browser: browser, task: task} <- [suites[suite]],
          %{"flake_occurrence_count" => count} = result when count > 0 <- results,
          do: {{test(result["name"]), browser}, task, result}

    results
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {{test, browser} = key, [{_, _, first} | _] = group} ->
      count = group |> Enum.map(fn {_, _, result} -> result["flake_occurrence_count"] end) |> Enum.sum()
      tasks = group |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
      linux = seen |> Map.get(key, []) |> Enum.find(&(&1["os"] == "linux"))

      %{
        test: test,
        browser: browser,
        file: Path.join("test", first["file"]),
        count: count,
        tasks: tasks,
        status: status(key in known, count),
        # Only numbers: `mix playwright.flakes` cleans and labels upstream's texts.
        upstream: linux && Map.take(linux, ~w(flaky runs recent_flaky recent_runs)),
        trend: linux && UpstreamFlakes.trend(linux)
      }
    end)
    |> Enum.sort_by(&{&1.trend != "newly flaky", -&1.count, &1.test, &1.browser})
  end

  defp test(name) do
    case Regex.run(@id, name) do
      [id] -> id
      nil -> name
    end
  end

  defp status(true, _), do: "known"
  defp status(false, count), do: if(count < @min_count, do: "rare", else: "new")

  @doc "The ranking as Markdown, for the job summary, with hints from upstream's data on other tests."
  def summary(ranking, known, upstream) do
    rows =
      for flake <- ranking do
        seen = if flake.upstream, do: Enum.join([UpstreamFlakes.counts(flake.upstream) | List.wrap(flake.trend)], ", ")
        "| #{escape(flake.test)} | #{flake.browser} | #{flake.count} | #{flake.status} | #{seen || "-"} |\n"
      end

    head = "| Test | Browser | Flakes (7 days) | Status | Upstream's CI (Linux) |\n|---|---|---|---|---|\n"
    table = if rows == [], do: "None in the last 7 days.\n", else: [head, rows]
    IO.iodata_to_binary(["## Flaky tests\n\n", table, hints(ranking, known, upstream)])
  end

  defp hints(_, _, nil), do: "\nNo data on upstream's CI.\n"

  defp hints(ranking, known, upstream) do
    trends = for %{"os" => "linux"} = row <- upstream["rows"], trend = UpstreamFlakes.trend(row), do: {trend, row}
    ours = MapSet.new(ranking, &{&1.test, &1.browser})
    stopped = for {"stopped", row} <- trends, {row["id"], row["browser"]} in known, do: row
    new = for {"newly flaky", row} <- trends, {row["id"], row["browser"]} not in ours, do: row

    [
      "\nUpstream's CI: #{upstream["from"]} to #{upstream["to"]}.\n",
      list("Re-check: known flakes that stopped upstream. Its fix may reach us only with the next bump", stopped),
      list("Newly flaky upstream, not with us", new |> Enum.sort_by(&(-&1["recent_flaky"])) |> Enum.take(10))
    ]
  end

  defp list(_, []), do: []

  defp list(title, rows),
    do: ["\n#{title}:\n\n", for(row <- rows, do: "- #{row["id"]} #{row["browser"]}: #{UpstreamFlakes.counts(row)}\n")]

  defp escape(text), do: text |> String.replace(~r/[|<>`\[\]\n]/, " ") |> String.slice(0, 120)
end
