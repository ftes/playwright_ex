defmodule Playwright.Credo.SharedTempPathTest do
  use Credo.Test.Case

  alias Playwright.Credo.SharedTempPath

  setup_all do
    # `mix check` already started the supervisor through Credo's CLI.
    unless Process.whereis(Credo.Supervisor) do
      {:ok, _apps} = Application.ensure_all_started(:credo)
    end

    :ok
  end

  test "flags VM-local counters under shared temp roots" do
    for root <- ["System.tmp_dir!()", "System.tmp_dir()", ~s("/tmp")] do
      ("Path.join(" <> root <> ~S|, "prefix-#{System.unique_integer([:positive])}.zip")|)
      |> to_source_file()
      |> run_check(SharedTempPath)
      |> assert_issue(%{line_no: 1})
    end
  end

  test "allows pid-qualified names, private roots and intentional fixed names" do
    ~S"""
    Path.join(System.tmp_dir!(), "prefix-#{System.pid()}-#{System.unique_integer()}")
    Path.join(private_dir, "#{System.unique_integer()}")
    Path.join("/tmp", "suite-results")
    """
    |> to_source_file()
    |> run_check(SharedTempPath)
    |> refute_issues()
  end
end
