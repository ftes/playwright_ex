defmodule Mix.Tasks.Playwright.Flakes.Pick do
  @shortdoc "Picks tonight's flaky test for the agent"
  @moduledoc """
  Usage: `mix playwright.flakes.pick DIR [TEST [BROWSER]]`

  Picks one of the `new` tests in `DIR/ranking.json`, by its count, that no open PR in `DIR/prs.json` names
  nor an open issue of the agent's in `DIR/issues.json`, and that has a failure in main's newest CI runs on
  RWX (`rwx`, logged in), as CI's counts are from PRs and experiments too. Prints what it skips, and writes the pick with that failure to `DIR/pick.json`, if
  there is one. With `TEST` (as the ranking names it; empty is none) it takes that one, whatever its
  status, under the same conditions.
  """
  use Mix.Task

  # A failure's first line in a task's log, after the time and the stream.
  @heading ~r/^(\S+)\t\w+\t  +\d+\) test (.+) \([\w.]+\)$/
  @lane ~r/^(?:test|connect)-(newest|oldest)-/

  @impl Mix.Task
  def run([dir, test, browser]) do
    [ranking, prs, issues] =
      for name <- ~w(ranking prs issues), do: dir |> Path.join(name <> ".json") |> File.read!() |> JSON.decode!()

    chosen = if test == "", do: Enum.filter(ranking, &(&1["status"] == "new")), else: [named!(ranking, test, browser)]
    candidates = Enum.filter(chosen, &(skip(&1, prs, issues) == nil))
    for flake <- chosen, why = skip(flake, prs, issues), do: Mix.shell().info("- skipped #{name(flake)}: #{why}")
    flake = if test == "", do: tonight(candidates, Date.utc_today()), else: List.first(candidates)

    with %{} <- flake, {:ok, failure} <- newest_failure(flake, dir) do
      report = clean(failure["report"])
      Mix.shell().info("\nTonight: #{name(flake)}. CI's newest failure:\n\n```text\n#{report}\n```")
      pick = flake |> Map.take(~w(test browser)) |> Map.merge(failure)
      File.write!(Path.join(dir, "pick.json"), JSON.encode!(pick))
    else
      nil when test != "" -> Mix.shell().info("\nNothing to fix: the test is skipped, as said above.")
      nil -> Mix.shell().info("\nNothing tonight: #{length(candidates)} candidates, and the day's slot is empty.")
      {:error, why} -> Mix.shell().info("\nNothing tonight: #{why}.")
    end
  end

  def run([dir]), do: run([dir, "", ""])
  def run([dir, test]), do: run([dir, test, ""])
  def run(_), do: Mix.raise("Usage: mix playwright.flakes.pick DIR [TEST [BROWSER]]")

  @doc "The ranking's entry of a test, which `browser` (or \"\") has to make unique."
  def named!(ranking, test, browser) do
    case Enum.filter(ranking, &(&1["test"] == test and browser in ["", &1["browser"]])) do
      [flake] ->
        flake

      [] ->
        Mix.raise(
          "No #{inspect(test)} #{browser} in the ranking, which has:\n" <> Enum.map_join(ranking, "\n", &name/1)
        )

      several ->
        Mix.raise("Give a browser, as it flakes on #{Enum.map_join(several, " and ", & &1["browser"])}")
    end
  end

  defp name(flake), do: "#{inspect(flake["test"])} (#{flake["browser"]}, #{flake["count"]} flakes)"

  @doc "Why the agent can't work on it, or `nil`."
  def skip(%{"test" => test, "file" => file, "tasks" => tasks} = flake, prs, issues \\ []) do
    first = "Test: `#{clean(test)}` on #{flake["browser"]}"
    issue = Enum.find(issues, &(hd(String.split(&1["body"] || "", ~r/\R/u)) == first))

    cond do
      not Enum.any?(tasks, &(&1 =~ @lane)) -> "headed or Selenium only"
      not File.exists?(file) or (id?(test) and not (File.read!(file) =~ test)) -> "not in the tree"
      Enum.any?(prs, &(clean(&1["title"] <> "\n" <> &1["body"]) =~ clean(test))) -> "an open PR names it"
      issue -> "issue ##{issue["number"]} is open"
      true -> nil
    end
  end

  # As flake-publish.py prints the test's name.
  defp clean(text), do: String.replace(text, "`", "'")

  defp id?(test), do: test =~ ~r/^[A-Z]{2}-\d{3}$/

  @doc "The day's of seven slots for the top candidates, so each has a night a week, or `nil`."
  def tonight(candidates, date),
    do: candidates |> Enum.sort_by(& &1["count"], :desc) |> Enum.at(rem(Date.day_of_year(date), 7))

  defp newest_failure(flake, dir) do
    runs =
      rwx!(~w(runs list --definition .rwx/ci.yml --branch main --limit 100 --json))
      |> JSON.decode!()
      |> Map.fetch!("Runs")

    runs = runs |> Enum.filter(&(&1["Trigger"] == "github.push")) |> Enum.take(20)
    if runs == [], do: Mix.raise("RWX lists no CI runs of main")
    changed = changed(flake["file"])

    found =
      for run <- runs,
          task <- flake["tasks"],
          [_, lane] <- [Regex.run(@lane, task)],
          log <- logs(run["ID"], task, dir) do
        log |> failures(flake) |> Enum.filter(&(&1.time > changed)) |> Enum.map(&Map.put(&1, :lane, lane))
      end

    case found |> List.flatten() |> Enum.max_by(& &1.time, fn -> nil end) do
      nil -> {:error, "#{name(flake)} has no failure in main's last #{length(runs)} runs since its file changed"}
      failure -> {:ok, Map.new(failure, fn {key, value} -> {to_string(key), value} end)}
    end
  end

  @doc "A flake's failures in a log, with their place in the source, which is in its file: others share names."
  def failures(log, %{"test" => test, "file" => file}) do
    lines = String.split(log, "\n")

    for {line, index} <- Enum.with_index(lines),
        [_, time, name] <- [Regex.run(@heading, line)],
        name == test or (id?(test) and test in String.split(name)),
        report = lines |> Enum.slice(index, 60) |> Enum.map(&(&1 |> String.split("\t", parts: 3) |> List.last())),
        [at] <- [Regex.run(~r/^ +(test\/[a-z0-9_\/]+_test\.exs:\d+)$/, Enum.at(report, 1, ""), capture: :all_but_first)],
        String.starts_with?(at, file <> ":"),
        do: %{time: time, at: at, report: report |> Enum.join("\n") |> String.slice(0, 6000)}
  end

  # A failure before the file's last change may be fixed by it.
  defp changed(file) do
    args = ["log", "-1", "--date=format-local:%Y-%m-%dT%H:%M:%SZ", "--format=%cd", "--", file]
    {date, 0} = System.cmd("git", args, env: [{"TZ", "UTC"}])
    String.trim(date)
  end

  # A cancelled run, or one whose scope skipped the task, has none.
  defp logs(run, task, dir) do
    target = Path.join([dir, "logs", run, task])
    File.mkdir_p!(target)
    System.cmd("rwx", ["logs", run, "--task", task, "--output", target], stderr_to_stdout: true)
    target |> Path.join("**/*.log") |> Path.wildcard() |> Enum.map(&File.read!/1)
  end

  defp rwx!(args) do
    case System.cmd("rwx", args) do
      {output, 0} -> output
      {_, status} -> Mix.raise("rwx #{hd(args)} failed (#{status}; its message is above)")
    end
  end
end
