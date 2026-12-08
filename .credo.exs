# Code shaped after upstream, and the facade generated from api.json, keeps its names
# (`isConnected` -> `is_connected`) and control flow, so checks that would reshape it are
# relaxed there only.
upstream_shaped = [
  ~r"lib/playwright/(api|client|isomorphic|matchers|protocol|runtime|utils)/",
  ~r"lib/playwright/driver.ex",
  ~r"lib/playwright/test/(test_info|test_tracing|html_formatter).ex",
  ~r"test/support/test_server.ex",
  ~r"test/support/utils.ex"
]

# `mix lint` compiles test/support first; standalone `mix credo` also works without a build.
requires =
  if Code.ensure_loaded?(Playwright.Credo.SharedTempPath), do: [], else: ["test/support/credo/shared_temp_path.ex"]

%{
  configs: [
    %{
      name: "default",
      requires: requires,
      files: %{included: ["lib/", "dev/", "test/", "config/", "scripts/", "mix.exs"], excluded: [~r"/_build/", ~r"/deps/"]},
      checks: %{
        extra: [
          {Playwright.Credo.SharedTempPath, []},
          {Credo.Check.Readability.PredicateFunctionNames, files: %{excluded: upstream_shaped}},
          {Credo.Check.Refactor.NegatedConditionsWithElse, files: %{excluded: upstream_shaped}},
          {Credo.Check.Refactor.MatchInCondition, files: %{excluded: upstream_shaped}},
          {Credo.Check.Refactor.CyclomaticComplexity, files: %{excluded: upstream_shaped}},
          {Credo.Check.Refactor.Nesting, files: %{excluded: upstream_shaped}}
        ]
      }
    }
  ]
}
