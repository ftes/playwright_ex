defmodule Playwright.Matchers.DiagnosticsDifferentialTest do
  use ExUnit.Case, async: true

  alias Playwright.Client.Locator
  alias Playwright.Differential
  alias Playwright.ExpectError
  alias Playwright.Matchers.MatcherHint
  alias Playwright.Matchers.MatcherUtils
  alias Playwright.Matchers.ToBeTruthy
  alias Playwright.Utils.Comparators

  @moduletag :tmp_dir
  @moduletag :differential

  test "visibility results and assertion failures", %{tmp_dir: tmp_dir} do
    # A user description renders identically in both languages.
    description = "Save changes"
    locator = Locator.new(nil, "#save") |> Locator.describe(description)
    hidden = %{matches: false, timedOut: true, received: %{value: "hidden"}, log: ["waiting", "  retrying"]}

    inputs =
      for is_not <- [true, false],
          response <- [hidden, %{matches: true}, %{matches: false, errorMessage: "page closed"}],
          do: ["visibility", description, is_not, response, "Save button"]

    Differential.compare(tmp_dir, inputs, fn [_, _, is_not, response, custom] ->
      state = %{utils: MatcherUtils, isNot: is_not, timeout: 500, promise: ""}
      query = fn _, _, _ -> response end
      result = ToBeTruthy.to_be_truthy(state, "toBeVisible", locator, "Locator", "visible", "", query)
      message = result.message.()
      error = if result.pass == is_not, do: ExpectError.new(%{result | message: message}, custom, []).message
      [result.pass, result.expected, message, error]
    end)
  end

  test "text snapshot diagnostics normalize newlines and retain separated hunks", %{tmp_dir: dir} do
    gap = Enum.map_join(1..15, "\n", &to_string/1)

    inputs = [
      ["snapshot", "text/plain", "a\r\nb", "a\nb"],
      ["snapshot", "text/plain", "x\n#{gap}\ny", "a\n#{gap}\nb"],
      ["snapshot", "application/octet-stream", "a\n\nb\n", "a\nb"]
    ]

    Differential.compare(dir, inputs, fn [_, mime, actual, expected] ->
      Comparators.get_comparator(mime).(actual, expected, %{})[:errorMessage]
    end)
  end

  test "two-line alignment and multiline diffs", %{tmp_dir: tmp_dir} do
    details = %{matcherName: "toHaveText", expectation: "expected", locator: "save", timedOut: true, timeout: 100}

    inputs =
      for diff <- ["Expected: a\nReceived: b", "- Expected\n+ Received\n\n- a\n+ b"],
          do: ["formatMatcherMessage", Map.put(details, :printedDiff, diff)]

    Differential.compare(tmp_dir, inputs, fn [_, d] -> MatcherHint.format_matcher_message(MatcherUtils, d) end)
  end
end
