defmodule Mix.Playwright.FlakesTest do
  use ExUnit.Case, async: true

  alias Mix.Playwright.Flakes

  @issues """
  # Upstream issues to re-check

  - **macOS WebKit `env:` skips** (9 tests, macOS 26: the proxy for localhost): no IDs.
  - **No parentheses**: mentions (AW-009, WebKit) later.
  - **Form post after a
    click** (AW-005, NE-017, WebKit): ...
  """

  @suites %{
    "newest-webkit" => %{browser: "webkit", task: "test-newest-webkit"},
    "newest-chromium" => %{browser: "chromium", task: "test-newest-chromium"},
    "oldest-chromium" => %{browser: "chromium", task: "test-oldest-chromium"}
  }

  defp flake(name, count) do
    # The fields of Captain's documented response that we don't read are left out.
    %{"name" => name, "file" => "upstream/a_test.exs", "flake_occurrence_count" => count, "last_seen_at" => nil}
  end

  defp rank(counts, opts \\ []) do
    Flakes.rank(counts, @suites, Flakes.known(@issues), opts[:upstream])
  end

  # `:repo_files`: reads files that `.rwx/ci.yml` hides from its test tasks. Its parity task runs these.
  @tag :repo_files
  test "suites/1 and known/1 parse .rwx/ci.yml and docs/upstream-issues.md" do
    suites = ".rwx/ci.yml" |> File.read!() |> Flakes.suites()

    assert suites["playwright_ex-newest-webkit"] == %{browser: "webkit", task: "test-newest-webkit"}
    assert suites["playwright_ex-newest-firefox-headful"] == %{browser: "firefox", task: "headful-firefox"}
    assert {"AW-005", "webkit"} in Flakes.known()
  end

  test "suites/1: every CI task with a suite, with its browser" do
    parsed = "  - key: a\n    env: {CAPTAIN_SUITE_ID: a, BROWSER: webkit}\n"
    assert Flakes.suites(parsed) == %{"a" => %{browser: "webkit", task: "a"}}
    unparsed = "  - key: b\n    env:\n      CAPTAIN_SUITE_ID: b\n      BROWSER: webkit\n"
    assert_raise RuntimeError, fn -> Flakes.suites(parsed <> unparsed) end
    assert_raise RuntimeError, fn -> Flakes.suites("") end
  end

  test "known/1: the IDs and browsers after an entry's title" do
    assert Flakes.known(@issues) == MapSet.new([{"AW-005", "webkit"}, {"NE-017", "webkit"}])
  end

  test "known/1 rejects an empty catalog or a malformed entry among valid ones" do
    assert_raise Mix.Error, ~r/No known flakes/, fn -> Flakes.known("") end

    for bad <- ["AW-005", "AW-005, WebKti", "AW-005, NE-17, WebKit", "AW-005 WebKit"] do
      assert_raise Mix.Error, ~r/Invalid flake/, fn -> Flakes.known(@issues <> "- **Race** (#{bad}): ...") end
    end
  end

  test "rank/4: sums the suites of a browser, most frequent first, without undefined suites" do
    counts = %{
      "newest-chromium" => [flake("describe PO-028 a", 1), flake("native test", 2), flake("gone", 0)],
      "oldest-chromium" => [flake("describe PO-028 a", 3)],
      "newest-webkit" => [flake("PO-028 a", 1)],
      "throwaway" => [flake("NE-143 b", 99)]
    }

    assert [
             %{test: "PO-028", browser: "chromium", count: 4, status: "new", tasks: tasks},
             %{test: "native test", browser: "chromium", count: 2, status: "new", file: "test/upstream/a_test.exs"},
             %{test: "PO-028", browser: "webkit", count: 1, status: "rare"}
           ] = rank(counts)

    assert Enum.sort(tasks) == ["test-newest-chromium", "test-oldest-chromium"]
  end

  test "rank/4: a known flake is known on its browser only" do
    counts = %{"newest-webkit" => [flake("AW-005 a", 6)], "newest-chromium" => [flake("AW-005 a", 6)]}
    assert Map.new(rank(counts), &{&1.browser, &1.status}) == %{"webkit" => "known", "chromium" => "new"}
  end

  defp row(id, browser, os, flaky, recent_flaky) do
    %{"id" => id, "browser" => browser, "os" => os, "flaky" => flaky, "runs" => 700, "error" => "untrusted"}
    |> Map.merge(%{"recent_flaky" => recent_flaky, "recent_runs" => 100})
  end

  defp data(rows), do: %{"from" => "2026-11-01", "to" => "2026-12-02", "rows" => rows}

  test "rank/4: upstream's Linux trend orders, but makes nothing eligible" do
    upstream = data([row("AA-001", "webkit", "linux", 4, 4), row("AA-002", "webkit", "macos", 4, 4)])
    counts = %{"newest-webkit" => [flake("AA-001 a", 1), flake("AA-002 b", 9)]}

    assert [%{test: "AA-001", trend: "newly flaky", status: "rare"} = first, %{test: "AA-002", upstream: nil}] =
             rank(counts, upstream: upstream)

    refute Map.has_key?(first.upstream, "error")
  end

  test "summary/3" do
    known = Flakes.known(@issues)
    assert Flakes.summary(rank(%{}), known, nil) =~ ~r/None in the last 7 days.*No data on upstream/s

    new = for n <- 101..112, do: row("ZZ-#{n}", "webkit", "linux", 4, 4)

    stopped =
      for {id, os} <- [{"AW-005", "linux"}, {"NE-017", "macos"}, {"ZZ-001", "linux"}], do: row(id, "webkit", os, 40, 0)

    upstream = data(stopped ++ new)
    ranking = rank(%{"newest-webkit" => [flake("AW-005 a", 2), flake("a | b", 2)]}, upstream: upstream)
    summary = Flakes.summary(ranking, known, upstream)

    assert summary =~ "| AW-005 | webkit | 2 | known | 40/700 (last 7 days 0/100), stopped |\n"
    assert summary =~ "| a   b | webkit |"
    assert [_, recheck, newly] = String.split(summary, ~r/\n(?=Re-check|Newly)/)
    assert recheck =~ "- AW-005 webkit" and not (recheck =~ "NE-017") and not (recheck =~ "ZZ-")
    assert length(Regex.scan(~r/^- ZZ-1/m, newly)) == 10
  end
end
