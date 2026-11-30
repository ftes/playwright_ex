defmodule Playwright.Test.ApiStepsTest do
  # `Playwright.Test.Recorder.on_api_call_begin/2` without the test's trace: a driver call is a
  # `pw:api` step only where a report shows it, the HTML and blob formatters' (upstream's JSON
  # reporter keeps `test.step` steps only, `json.ts`). Not async: the formatters' tables are named, global.
  use ExUnit.Case, async: false

  alias Playwright.Test.Pool

  # The call's `userData` (its step's completion) in a fake test without a trace, with the tables of
  # `formatters` (their names) in place.
  defp api_step?(formatters) do
    tables =
      for formatter <- formatters,
          :ets.whereis(formatter) == :undefined,
          do: :ets.new(formatter, [:named_table, :public])

    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        Playwright.Test.__register__(
          Map.merge(
            %{
              test_pid: self(),
              module: __MODULE__,
              test: :"test t#{System.unique_integer([:positive])}",
              file: __ENV__.file,
              line: 1,
              timeout: 60_000,
              "playwright.test": :marked
            },
            Map.new(Playwright.Test.use(trace: :off))
          )
        )

        data = %{frames: [], title: nil}
        channel = %{type: "Frame", method: "setContent", params: %{html: "<h1>One</h1>"}}
        send(parent, {:result, Playwright.Test.Recorder.on_api_call_begin(data, channel)})
      end)

    on_exit(fn -> Pool.release(pid) end)
    assert_receive {:result, result}, 5000
    assert_receive {:DOWN, ^ref, :process, _, _}
    for table <- tables, do: :ets.delete(table)
    match?(%{userData: _}, result)
  end

  test "without a trace, a driver call is a step for the HTML and blob formatters, not the JSON formatter alone" do
    refute api_step?([])
    refute api_step?([Playwright.Test.JSONFormatter])
    assert api_step?([Playwright.Test.HTMLFormatter])
    assert api_step?([Playwright.Test.BlobFormatter])
  end
end
