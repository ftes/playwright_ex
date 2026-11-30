defmodule Playwright.Test.ReportTest do
  # `Playwright.Test.Report`, the reporter API's suite of the report formatters.
  use ExUnit.Case, async: true

  alias Playwright.Test.Report

  defp test_case(id, line),
    do: %{
      type: :test,
      id: id,
      title: "passes",
      location: %{file: "/t/a_test.exs", line: line, column: 0},
      file: "a_test.exs",
      describe: nil,
      project_name: "",
      project_order: {-1, ""},
      results: []
    }

  # An empty option is unset, as upstream's `||`: `output_folder: ""` is the default folder, not the
  # working directory, which `on_end/2` would clear.
  test "an empty output_folder is the default one" do
    for value <- ["", nil] do
      options =
        Playwright.Test.HTMLFormatter._resolve_options(%{_options: %{outputFolder: value, attachmentsBaseURL: value}})

      assert options.outputFolder == Path.expand("playwright-report")
      assert options.attachmentsBaseURL == "data/"
    end
  end

  # A chunk of the test's stdout that isn't UTF-8 (`Playwright.Test.Stdio` keeps the bytes): read
  # as upstream's `chunk.toString('utf-8')`, its invalid bytes U+FFFD, so the report's
  # `strip_ansi_escapes/1` (a `/u` regex) can read it.
  test "a stdout chunk that isn't UTF-8 is read with replacements" do
    attachment = Playwright.Test.HTMLFormatter.stdio_attachment(<<255, "a", 0xE2, 0x82>>, "stdout")
    assert attachment.body == "\uFFFDa\uFFFD"
    assert Playwright.Isomorphic.StringUtils.strip_ansi_escapes(attachment.body) == attachment.body
  end

  # A text attachment's body as upstream's `a.body.toString(charset || 'utf-8')`: Node's decodings
  # (the expected strings are Node 24's for these bytes), an encoding Node doesn't know `:error`
  # (upstream's throw: the body is written as a file).
  test "a text attachment's body is decoded as Node's Buffer.toString" do
    body = <<255, 0x61, 0xE9, 0xC3>>
    decode = &Playwright.Test.HTMLFormatter.HtmlBuilder.buffer_to_string(body, &1)

    assert decode.(nil) == {:ok, "\uFFFDa\uFFFD\uFFFD"}
    assert decode.("UTF-8") == {:ok, "\uFFFDa\uFFFD\uFFFD"}
    assert decode.("latin1") == {:ok, "\u00FFa\u00E9\u00C3"}
    assert decode.("ascii") == {:ok, "\u007FaiC"}
    assert decode.("utf16le") == {:ok, "\u61FF\uC3E9"}
    assert decode.("base64") == {:ok, "/2Hpww=="}
    assert decode.("base64url") == {:ok, "_2Hpww"}
    assert decode.("hex") == {:ok, "ff61e9c3"}
    assert decode.("iso-8859-1") == :error
  end

  # A failure message that isn't UTF-8 (`flunk("got " <> <<255>>)`): report-bound text is a JS
  # string, its invalid bytes U+FFFD, wherever it's taken from (the reports' results, the trace's
  # error event, `error-context.md`, a failed module's error), so the code frame's `/u` regex and
  # `JSON.encode!/1` take it.
  test "a failure message that isn't UTF-8 is report text with replacements" do
    failure = {:error, %ExUnit.AssertionError{message: "got " <> <<255>>}, []}
    error = Playwright.Test.TestInfo.test_info_error(failure)
    assert error.message == "ExUnit.AssertionError: got \uFFFD"
    assert String.valid?(error.stack)
    assert JSON.encode!(error) =~ "got"
    assert Playwright.Test.TestTracing._format_error(error) |> String.valid?()

    location = %{file: __ENV__.file, line: __ENV__.line, column: 1}
    assert Playwright.Test.HTMLFormatter.create_error_codeframe(error.message, location) |> String.valid?()

    assert Playwright.Test.ErrorContext.build_error_context(%{
             title_path: ["t"],
             location: {__ENV__.file, __ENV__.line},
             errors: [Playwright.Test.ErrorContext.error(failure)],
             page_snapshot: nil
           }) =~ "got \uFFFD"

    assert %{message: message} =
             Playwright.Test.GitHubFormatter.format_error(
               {%ExUnit.TestModule{name: __MODULE__, file: __ENV__.file}, [failure]}
             )

    assert String.valid?(message)
  end

  test "two modules' tests of one title and file get distinct ids of upstream's shape" do
    id = Report.test_id("a_test.exs", ["passes"], "")
    [%{suites: [%{entries: entries}]}] = Report.project_suites([test_case(id, 3), test_case(id, 9), test_case(id, 15)])
    ids = Enum.map(entries, & &1.id)

    assert hd(ids) == id
    assert length(Enum.uniq(ids)) == 3
    for id <- ids, do: assert(id =~ ~r/^[0-9a-f]{20}-[0-9a-f]{20}$/)
    # The file's part stays.
    assert Enum.uniq(Enum.map(ids, &binary_part(&1, 0, 21))) == [binary_part(id, 0, 21)]
  end

  test "an expected failure's result keeps a later failure ExUnit reported (an on_exit callback's)" do
    body = {:error, %ExUnit.AssertionError{message: "expected"}, []}
    teardown = {:error, %RuntimeError{message: "teardown"}, []}
    tags = Map.merge(%{file: "/t/a_test.exs", line: 1}, Map.new(Playwright.Test.fail()))
    test = %ExUnit.Test{name: :"test t", module: __MODULE__, tags: tags, state: {:failed, [teardown]}}

    assert %{state: {:failed, [^body, ^teardown]}} = Report.body_result(test, %{status: :failed, failures: [body]})

    # An unexpected pass: ExUnit's failure of the inversion goes, a later one stays.
    inversion = {:error, %ExUnit.AssertionError{message: "Expected to fail, but passed."}, []}
    passed = %{test | state: {:failed, [inversion, teardown]}}
    assert %{state: {:failed, [^teardown]}} = Report.body_result(passed, %{status: :passed, failures: []})
    assert %{state: nil} = Report.body_result(%{test | state: {:failed, [inversion]}}, %{status: :passed, failures: []})
  end
end
