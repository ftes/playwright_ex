defmodule Mix.Playwright.FlakesTest do
  use ExUnit.Case, async: true

  alias Mix.Playwright.Flakes

  @porting """
  - **Before the section** (ZZ-001, WebKit): ignored.

  ### Upstream issues to re-check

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
    Flakes.rank(counts, @suites, Flakes.known(@porting), opts[:upstream], opts[:runs] || 10, opts[:previous])
  end

  test "suites/1: every CI task with a suite, with its browser" do
    suites = ".rwx/ci.yml" |> File.read!() |> Flakes.suites()

    assert suites["playwright_ex-newest-webkit"] == %{browser: "webkit", task: "test-newest-webkit"}
    assert suites["playwright_ex-newest-firefox-headful"] == %{browser: "firefox", task: "headful-firefox"}
    assert map_size(suites) == length(Regex.scan(~r/\{.*CAPTAIN_SUITE_ID: /, File.read!(".rwx/ci.yml")))
  end

  test "known/1: the IDs and browsers after an entry's title" do
    assert Flakes.known(@porting) == MapSet.new([{"AW-005", "webkit"}, {"NE-017", "webkit"}])
    assert %MapSet{} = "PORTING.md" |> File.read!() |> Flakes.known()
  end

  test "rank/6: sums the suites of a browser, most frequent first, without undefined suites" do
    counts = %{
      "newest-chromium" => [flake("describe PO-028 a", 1), flake("native test", 2), flake("gone", 0)],
      "oldest-chromium" => [flake("describe PO-028 a", 3)],
      "newest-webkit" => [flake("PO-028 a", 1)],
      "throwaway" => [flake("NE-143 b", 99)]
    }

    assert [
             %{test: "PO-028", browser: "chromium", count: 4, rate: 0.4, status: "new", tasks: tasks},
             %{test: "native test", browser: "chromium", count: 2, status: "new", file: "test/upstream/a_test.exs"},
             %{test: "PO-028", browser: "webkit", count: 1, status: "rare"}
           ] = rank(counts)

    assert Enum.sort(tasks) == ["test-newest-chromium", "test-oldest-chromium"]
  end

  test "rank/6: a known flake is known on its browser only, until its rate rises" do
    counts = %{"newest-webkit" => [flake("AW-005 a", 6)], "newest-chromium" => [flake("AW-005 a", 6)]}
    status = fn opts -> Map.new(rank(counts, opts), &{&1.browser, &1.status}) end
    previous = fn rate -> [%{"test" => "AW-005", "browser" => "webkit", "rate" => rate}] end

    assert status.([]) == %{"webkit" => "known", "chromium" => "new"}
    assert status.(previous: previous.(0.3))["webkit"] == "known"
    assert status.(previous: previous.(0.1))["webkit"] == "risen"
    assert status.(previous: [])["webkit"] == "risen"
    # As many flakes in more runs.
    assert status.(previous: previous.(0.1), runs: 60)["webkit"] == "known"
  end

  test "rank/6: cites upstream's sightings on the same browser" do
    upstream = [
      %{"id" => "PO-028", "browser" => "chromium", "runs" => 5678, "flaky" => 127, "last_run" => 1}
      |> Map.merge(%{"from" => "2026-11-01", "to" => "2026-12-02"})
    ]

    counts = %{"newest-webkit" => [flake("PO-028 a", 2)], "newest-chromium" => [flake("PO-028 a", 2)]}

    assert [%{browser: "chromium", evidence: evidence}, %{browser: "webkit", evidence: nil, upstream: nil}] =
             rank(counts, upstream: upstream)

    assert evidence ==
             "flaky in 127 of 5678 runs in upstream's CI, 2026-11-01 to 2026-12-02 (its branches, not our pin; any OS; " <>
               "workers shared between tests), last https://github.com/microsoft/playwright/actions/runs/1"
  end

  test "summary/3" do
    known = Flakes.known(@porting)
    assert rank(%{}) == []
    assert Flakes.summary([], known, nil) =~ ~r/None in the last 7 days.*unavailable/s

    upstream = [%{"id" => "AW-005", "browser" => "webkit", "runs" => 9, "flaky" => 1}]
    ranking = rank(%{"newest-webkit" => [flake("AW-005 a", 2), flake("a | b", 2)]}, upstream: upstream)
    summary = Flakes.summary(ranking, known, upstream)
    assert summary =~ "| AW-005 | webkit | 2 | known | 1/9 |\n"
    assert summary =~ "| a   b | webkit |"
    assert summary =~ "not flaky in upstream's CI now: NE-017 webkit."
  end
end
