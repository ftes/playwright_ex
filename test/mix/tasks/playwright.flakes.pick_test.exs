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
  end

  test "tonight/2: one of the top seven by the day" do
    assert for(day <- 0..6, do: Pick.tonight(Enum.to_list(1..8), Date.add(~D[2026-01-07], day))) == Enum.to_list(1..7)
    assert Pick.tonight([1], ~D[2026-01-08]) == nil
  end
end
