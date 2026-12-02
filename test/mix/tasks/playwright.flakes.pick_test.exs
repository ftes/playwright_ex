defmodule Mix.Tasks.Playwright.Flakes.PickTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Playwright.Flakes.Pick

  test "failures/2: by ID or exact name, with the place" do
    log = """
    2026-12-02T07:43:32.166Z\tstdout\t  1) test reuse launch BC-075 should reset (Playwright.Library.BrowsercontextReuseTest)
    2026-12-02T07:43:32.166Z\tstdout\t     test/upstream/library/browsercontext_reuse_test.exs:172
    2026-12-02T07:43:32.166Z\tstdout\t     ** (ExUnit.TimeoutError) test timed out
    2026-12-02T07:44:32.166Z\tstdout\t  2) test signs up twice (A.B)
    2026-12-02T07:44:32.166Z\tstdout\t     test/guides/a_test.exs:3
    """

    flake = &%{"test" => &1, "file" => &2}

    assert [%{time: "2026-12-02T07:43:32.166Z", at: at, report: report}] =
             Pick.failures(log, flake.("BC-075", "test/upstream/library/browsercontext_reuse_test.exs"))

    assert at == "test/upstream/library/browsercontext_reuse_test.exs:172"
    assert report =~ "TimeoutError" and not (report =~ "stdout")
    assert [%{at: "test/guides/a_test.exs:3"}] = Pick.failures(log, flake.("signs up twice", "test/guides/a_test.exs"))
    assert Pick.failures(log, flake.("signs up", "test/guides/a_test.exs")) == []
    # Another file's test of the same name.
    assert Pick.failures(log, flake.("signs up twice", "test/guides/b_test.exs")) == []
  end

  test "skip/2" do
    file = "test/upstream/library/browsercontext_reuse_test.exs"
    flake = %{"test" => "BC-075", "file" => file, "tasks" => ["headful-webkit", "connect-oldest-chromium"]}
    prs = [%{"title" => "Fix", "body" => "AW-005"}]

    assert Pick.skip(flake, prs) == nil
    assert Pick.skip(%{flake | "tasks" => ["headful-webkit"]}, prs) =~ "headed"
    assert Pick.skip(%{flake | "test" => "ZZ-999"}, prs) == "not in the tree"
    assert Pick.skip(%{flake | "test" => "probe", "file" => "test/probe_test.exs"}, prs) == "not in the tree"
    assert Pick.skip(flake, [%{"title" => "Fix BC-075", "body" => ""}]) =~ "open PR"
    # The agent's own PR of a native test: its name is in the body, as flake-publish.py prints it.
    assert Pick.skip(%{flake | "test" => "a `b` c"}, [%{"title" => "Fix", "body" => "Test: `a 'b' c`"}]) =~ "open PR"

    # As flake-publish.py opens it. The rest of its body is the model's.
    issue = &[%{"number" => 7, "body" => &1}]
    flake = Map.merge(flake, %{"test" => "✅ Å", "browser" => "webkit"})
    assert Pick.skip(flake, [], issue.("Test: `✅ Å` on webkit\r\n\r\nx")) == "issue #7 is open"
    assert Pick.skip(flake, [], issue.("Test: `✅ Å` on firefox\nTest: `✅ Å` on webkit")) == nil
    assert Pick.skip(flake, [], issue.(nil)) == nil
  end

  test "tonight/2: one of the top seven by count, by the day" do
    flakes = for count <- 1..8, do: %{"count" => count}
    assert for(day <- 0..6, do: Pick.tonight(flakes, Date.add(~D[2026-01-07], day))["count"]) == Enum.to_list(8..2//-1)
    assert Pick.tonight([%{"count" => 1}], ~D[2026-01-08]) == nil
  end

  test "named!/3" do
    ranking =
      for {test, browser} <- [{"HA-012", "webkit"}, {"BT-034", "chromium"}, {"BT-034", "firefox"}],
          do: %{"test" => test, "browser" => browser, "count" => 1, "status" => "known"}

    assert %{"browser" => "webkit"} = Pick.named!(ranking, "HA-012", "")
    assert %{"browser" => "firefox"} = Pick.named!(ranking, "BT-034", "firefox")
    assert_raise Mix.Error, ~r/chromium and firefox/, fn -> Pick.named!(ranking, "BT-034", "") end
    assert_raise Mix.Error, ~r/"HA-01".*"HA-012" \(webkit/s, fn -> Pick.named!(ranking, "HA-01", "") end
    assert_raise Mix.Error, fn -> Pick.named!(ranking, "HA-012", "firefox") end
  end
end
