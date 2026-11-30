defmodule Mix.Tasks.Playwright.MergeReportsTest do
  # `mix playwright.merge_reports`: the reporters' options are the runner's config, which a project
  # keeps in `config/test.exs` (`mix test` reads it): run in another environment, the task says so.
  use ExUnit.Case, async: true

  test "outside the test environment, a hint when config/test.exs sets report options the config lacks" do
    test_exs = {:ok, ~s|config :playwright, :test, json_output_file: "report.json"|}
    hint = Mix.Tasks.Playwright.MergeReports.env_hint(:dev, test_exs, [])
    assert hint =~ ":json_output_file"
    assert hint =~ "MIX_ENV=test mix playwright.merge_reports"

    assert Mix.Tasks.Playwright.MergeReports.env_hint(:test, test_exs, []) == nil
    assert Mix.Tasks.Playwright.MergeReports.env_hint(:dev, test_exs, json_output_file: "report.json") == nil
    assert Mix.Tasks.Playwright.MergeReports.env_hint(:dev, {:ok, "config :playwright, :test, trace: :on"}, []) == nil
    assert Mix.Tasks.Playwright.MergeReports.env_hint(:dev, {:error, :enoent}, []) == nil
  end

  test "a missing directory raises" do
    assert_raise Mix.Error, ~r/Directory does not exist/, fn ->
      Mix.Tasks.Playwright.MergeReports.run(["does-not-exist-#{System.unique_integer([:positive])}"])
    end
  end
end
