defmodule Mix.Playwright.UpstreamFlakesTest do
  use ExUnit.Case, async: true

  alias Mix.Playwright.UpstreamFlakes

  defp row(id, browser, os, flaky, runs, recent_flaky, recent_runs) do
    %{"id" => id, "browser" => browser, "os" => os, "flaky" => flaky, "runs" => runs, "last" => "2026-12-01"}
    |> Map.merge(%{"recent_flaky" => recent_flaky, "recent_runs" => recent_runs, "last_run" => 1})
    |> Map.merge(%{"bot" => "ubuntu", "error" => "Error: a\nb"})
  end

  defp data(rows), do: %{"from" => "2026-11-01", "to" => "2026-12-02", "rows" => rows}

  test "trend/1 needs enough runs" do
    trend = fn flaky, runs, recent, recent_runs ->
      UpstreamFlakes.trend(row("A", "b", "c", flaky, runs, recent, recent_runs))
    end

    assert trend.(267, 2351, 0, 414) == "stopped"
    assert trend.(3, 683, 0, 110) == nil
    assert trend.(37, 3422, 37, 633) == "newly flaky"
    assert trend.(2, 700, 2, 100) == nil
    assert trend.(116, 3422, 15, 633) == nil
    assert trend.(3, 10, 3, 10) == "newly flaky"
  end

  test "report/3" do
    pr = %{"closed_at" => "2026-11-19T20:48:05Z", "html_url" => "https://x/1", "title" => "fix it"}
    data = data([row("AW-005", "webkit", "linux", 0, 683, 0, 110), row("AW-005", "webkit", "macos", 1, 614, 0, 97)])
    report = UpstreamFlakes.report(data, "AW-005", [pr])

    assert report =~ "2026-11-01 to 2026-12-02"
    assert report =~ "  2026-11-19 https://x/1 fix it\n"
    assert report =~ "webkit linux: 0/683 (last 7 days 0/110)\n\n"
    assert report =~ "webkit macos: 1/614 (last 7 days 0/97)\n  last 2026-12-01 on ubuntu: https://"
    assert report =~ "    Error: a\n    b\n"
    assert report =~ "don't compare"
    assert UpstreamFlakes.report(data, "AW-006", []) =~ "Not seen flaky"
  end

  test "report/3 prints no control characters of upstream's" do
    evil = "\e[31mred\e[0m \e]52;c;eA==\aclip \e]8;;https://x\e\\link\r\u202E\u009B\nnext"
    row = %{row("AW-005", "webkit", "linux", 1, 9, 0, 1) | "error" => evil, "bot" => "b\e[2J"}
    pr = %{"closed_at" => "2026-11-19T20:48:05Z", "html_url" => "https://x/1", "title" => "t\e[2J"}
    report = UpstreamFlakes.report(data([row]), "AW-005", [pr])

    assert report =~ "on b: https"
    assert report =~ "untrusted):\n    red clip link\n    next\n"
    assert report =~ "https://x/1 t\n"
    refute report =~ ~r/(?!\n)[\p{Cc}\p{Cf}]/u

    long = UpstreamFlakes.report(data([%{row | "error" => String.duplicate("x", 5000)}]), "AW-005", [])
    assert long |> String.graphemes() |> Enum.count(&(&1 == "x")) < 1100
  end

  test "newest/1: from the default branch, not a fork's or an expired one" do
    artifact = fn id, branch, head, expired ->
      run = %{"head_branch" => branch, "head_repository_id" => head, "repository_id" => 1}
      %{"id" => id, "created_at" => "2026-12-0#{id}", "expired" => expired, "workflow_run" => run}
    end

    assert UpstreamFlakes.newest(%{"artifacts" => []}) == nil

    artifacts = [artifact.(1, "main", 1, false), artifact.(2, "main", 1, false), artifact.(3, "main", 2, false)]
    artifacts = artifacts ++ [artifact.(4, "x", 1, false), artifact.(5, "main", 1, true)]
    assert UpstreamFlakes.newest(%{"artifacts" => artifacts}) == 2
  end
end
