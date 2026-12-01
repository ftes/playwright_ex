defmodule Mix.Tasks.Playwright.CodegenTest do
  use ExUnit.Case, async: true

  @moduletag timeout: 120_000

  # The driver's CLI test hooks: a headless browser and Inspector, closed after 2 seconds.
  @cli_env [
    {"PWTEST_CLI_HEADLESS", "1"},
    {"PWTEST_CLI_IS_UNDER_TEST", "1"},
    {"PWTEST_CLI_EXIT_AFTER_TIMEOUT", "2000"}
  ]

  @tag :tmp_dir
  test "writes the recording to a file", %{tmp_dir: tmp_dir} do
    output = Path.join(tmp_dir, "sign_up_test.exs")
    browser = Playwright.TestBrowser.name()
    args = ["-o", output, "--browser", browser, "--color-scheme", "dark", "data:text/html,<h1>Hi</h1>"]

    log =
      ExUnit.CaptureIO.capture_io(fn ->
        assert Mix.Tasks.Playwright.Codegen.record(args, env: @cli_env) == 0
      end)

    assert log =~ "Wrote #{output}"

    assert File.read!(output) == """
           defmodule SignUpTest do
             use Playwright.Case, async: true, color_scheme: :dark

             test "test", %{page: page} do
               Page.goto!(page, "data:text/html,<h1>Hi</h1>")
             end
           end
           """
  end
end
