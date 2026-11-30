defmodule Playwright.Test.Report do
  @moduledoc false
  # Elixir only: what the report formatters (`Playwright.Test.JSONFormatter`,
  # `Playwright.Test.HTMLFormatter`, `Playwright.Test.BlobFormatter`) share. A test's Playwright
  # fields come from `Playwright.Test`'s end of the test, in its `on_exit` (`put_result/6`), which
  # ExUnit runs before it reports the test: a row of each running formatter's table, which it
  # takes on `test_finished`.
  #
  # And the reporter API's suite of a run (`packages/playwright/types/testReporter.d.ts`:
  # `Suite`, `TestCase`, `TestResult`, `TestStep`, as `isomorphic/teleReceiver.ts`'s classes
  # hold them), built from ExUnit's tests and those rows, for the HTML and blob formatters. Maps
  # with the JS field names; `outcome` is a field (upstream's `test.outcome()`), as ExUnit's result of a rerun
  # under `mix test --failed` (`flaky`) is not in the test's results; `type` tells a suite
  # (`:project`, `:file`, `:describe`) from a test (`:test`).

  alias Playwright.Test.GitHubFormatter
  alias Playwright.Test.Options
  alias Playwright.Test.TestInfo

  @doc """
  An option's value, `nil` for an empty string: unset, as upstream's `options.x || default`
  treats `""` (an empty `output_folder` is not the working directory).
  """
  def present(""), do: nil
  def present(value), do: value

  @doc "The tables of the report formatters, each named after its module."
  def tables, do: [Playwright.Test.JSONFormatter, Playwright.Test.HTMLFormatter, Playwright.Test.BlobFormatter]

  @doc """
  Whether a formatter that reports the API calls' steps (`pw:api`) runs: the HTML formatter's and
  the blob formatter's (upstream's `teleEmitter.ts` sends every step), not the JSON formatter's,
  which keeps `test.step` steps only, as upstream's (`json.ts`).
  """
  def api_steps_listening?,
    do: Enum.any?([Playwright.Test.HTMLFormatter, Playwright.Test.BlobFormatter], &(:ets.whereis(&1) != :undefined))

  @doc "Whether a report formatter runs (its table exists), for `Playwright.Test` to keep a test's steps and result."
  def listening?, do: Enum.any?(tables(), &(:ets.whereis(&1) != :undefined))

  @doc """
  The end of the registered test `test` (`Playwright.Test.__finish__/2`): its `status`
  (`Playwright.Test.info/1`'s), `attachments` (`Playwright.Test.TestInfo.attachments/1`), `steps`
  (`TestInfo.take_steps/1`), `failures` (`Playwright.Test.Results.result/2`'s, the errors of a
  test of `Playwright.Test.fail/2` that ExUnit passed) and `stdout` (`Playwright.Test.Stdio`), for
  each formatter's `test_finished`.
  """
  def put_result(test, status, attachments, steps, failures \\ [], stdout \\ []) do
    result = %{
      status: status,
      failures: failures,
      stdout: stdout,
      retry: test.retry,
      start_time: test.start_time,
      timeout: test.test_timeout,
      attachments: attachments,
      steps: steps
    }

    for table <- tables(), :ets.whereis(table) != :undefined do
      # The formatter stopped meanwhile.
      try do
        :ets.insert(table, {test.report_key, result})
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  @doc "Takes the row of the ExUnit `test` from `table` (`put_result/6`'s), `nil` without one."
  def take_result(table, %ExUnit.Test{} = test) do
    case :ets.take(table, {test.module, test.name, test.parameters}) do
      [{_key, result}] -> result
      [] -> nil
    end
  end

  @doc "suiteUtils.ts `bindFileSuiteToProject`'s `test.id`."
  def test_id(file, titles, project_id) do
    file_id = binary_part(TestInfo.calculate_sha1(file), 0, 20)
    test_id_expression = "[project=#{project_id}]#{file}\x1e#{Enum.join(titles, "\x1e")}"
    file_id <> "-" <> binary_part(TestInfo.calculate_sha1(test_id_expression), 0, 20)
  end

  @doc "`test.annotations` of a test's tags (`Playwright.Test.annotate/1`, `fail/2`), without `location`."
  def annotations(test), do: Enum.map(Options.annotations(test.tags), &Map.take(&1, [:type, :description]))

  @doc "`test.expectedStatus`: `skipped` (ExUnit's skip), else `failed` with a `fail` annotation."
  def expected_status(test) do
    if match?({:skipped, _}, test.state),
      do: "skipped",
      else: test.tags |> Options.annotations() |> Options.expected_status() |> Atom.to_string()
  end

  @doc """
  ExUnit's state of the body's result, for a test of `Playwright.Test.fail/2`, whose ExUnit result
  is the inverse: passed (no errors, as upstream's) or failed with its failures, each with ExUnit's
  other failures (a later `on_exit` callback's), less the inversion's own "Expected to fail, but
  passed.". Past the timeout ExUnit's result isn't inverted.
  """
  def body_result(test, %{status: status, failures: failures}) when status in [:passed, :failed] do
    if expected_status(test) == "failed" do
      others = for failure <- exunit_failures(test), !expected_to_fail?(failure), do: failure

      case {status, others} do
        {:passed, []} -> %{test | state: nil}
        {:passed, others} -> %{test | state: {:failed, others}}
        {:failed, others} -> %{test | state: {:failed, Enum.uniq(for({_, _, _} = f <- failures, do: f) ++ others)}}
      end
    else
      test
    end
  end

  def body_result(test, _result), do: test

  defp exunit_failures(%ExUnit.Test{state: {:failed, failures}}), do: failures
  defp exunit_failures(_test), do: []

  defp expected_to_fail?({:error, %ExUnit.AssertionError{message: "Expected to fail, but passed."}, _stack}), do: true
  defp expected_to_fail?(_failure), do: false

  @doc """
  `result.status` of a test (`body_result/2`'s): ExUnit's, a failure past the test's timeout
  `timedOut` (`Playwright.Test`'s `timed_out`, or ExUnit's timeout).
  """
  def status(%ExUnit.Test{state: state}, result) do
    case state do
      nil ->
        "passed"

      {:failed, failures} ->
        timed_out? =
          match?(%{status: :timed_out}, result) or Enum.any?(failures, &match?({_, %ExUnit.TimeoutError{}, _}, &1))

        if timed_out?, do: "timedOut", else: "failed"

      _skipped ->
        "skipped"
    end
  end

  @doc """
  The reporter API's `TestCase` of the ExUnit `test` and its row (`take_result/2`, `nil` for a
  test without `Playwright.Test`), reported at `end_time` (ms), by `this` (a formatter's state,
  with the run's `retry` and the `deps` for the errors' locations, as
  `GitHubFormatter.format_result_failure/2` takes it). With Elixir-only `file` (relative to
  `test/`), `describe` (`{title, line}`) and `project_name`, for `project_suites/2`.
  """
  def test_case(this, %ExUnit.Test{} = test, result, end_time) do
    [_file | titles] = TestInfo.title_path(Map.put(test.tags, :test, test.name))
    file = Path.relative_to(Path.expand(test.tags.file), TestInfo.test_dir(), force: true)
    project_name = TestInfo.project_name(test.parameters)

    %{
      type: :test,
      id: test_id(file, titles, project_name),
      title: List.last(titles),
      location: %{file: Path.expand(test.tags.file), line: test.tags.line, column: 0},
      annotations: annotations(test),
      # ExUnit's tags are not Playwright's `@tag`s.
      tags: [],
      expectedStatus: expected_status(test),
      timeout: timeout(if(result, do: result.timeout, else: Options.ex_unit_timeout(test.tags))),
      retries: 0,
      repeatEachIndex: 0,
      outcome: Atom.to_string(GitHubFormatter.outcome(this, test)),
      # A test not run after a failed `setup_all` has no result, as upstream's did-not-run test.
      results: if(match?({:invalid, _}, test.state), do: [], else: [test_result(this, test, result, end_time)]),
      file: file,
      describe: if(describe = test.tags[:describe], do: {describe, test.tags[:describe_line] || 0}),
      project_name: project_name,
      project_order: {TestInfo.parameters_index(test.module, test.parameters) || -1, project_name}
    }
  end

  defp test_result(this, test, result, end_time) do
    duration = div(test.time, 1000)
    body = body_result(test, result)
    errors = if match?({:failed, _}, body.state), do: GitHubFormatter.format_result_failure(this, body), else: []

    %{
      retry: result[:retry] || this.retry,
      # ExUnit runs modules, not workers.
      workerIndex: -1,
      parallelIndex: -1,
      # Without `Playwright.Test`'s start, its end (after `on_exit`) less its duration.
      startTime: result[:start_time] || end_time - duration,
      duration: duration,
      status: status(body, result),
      # `TestError`s: ExUnit's text of each failure, without its header, at its location.
      errors:
        for(
          %{message: message, location: location} <- errors,
          do: %{message: message, location: location && Map.put(location, :column, 0)}
        ),
      attachments: result[:attachments] || [],
      annotations: annotations(test),
      stdout: result[:stdout] || [],
      stderr: [],
      steps: test_steps(result[:steps] || [])
    }
  end

  # `TestStep`s of `TestInfo.take_steps/1`'s rows.
  defp test_steps(steps) do
    for step <- steps do
      %{
        title: step.title,
        subtitle: step.subtitle,
        category: step.category,
        params: step[:params],
        startTime: step.startWallTime,
        duration: step.duration,
        location: step[:location],
        error: step.error,
        attachments: step[:attachments] || [],
        annotations: step[:annotations] || [],
        steps: test_steps(step.steps)
      }
    end
  end

  @doc """
  The project suites of `tests` (`test_case/4`'s), the projects in their order, each with its file
  suites (by file), each with its tests and a suite per `describe`, in the order of their lines.
  """
  def project_suites(tests) do
    tests
    |> unique_ids()
    |> Enum.group_by(&elem(&1.project_order, 1))
    |> Enum.sort_by(fn {_name, project_tests} -> project_tests |> Enum.map(& &1.project_order) |> Enum.min() end)
    |> Enum.map(fn {name, project_tests} ->
      %{type: :project, title: name, project: %{name: name}, suites: file_suites(project_tests)}
    end)
  end

  # Elixir only: a test's id is its file's and titles' (`test_id/3`), which two modules of one file
  # may share, where upstream rejects a duplicate title: the later ones get an id of the same
  # shape, the file's part and a hash of the id and its count, as the reports' tests are by id
  # (and `Playwright.Test.MergeReports` salts an id by appending to it).
  defp unique_ids(tests) do
    {tests, _seen} =
      Enum.map_reduce(tests, %{}, fn test, seen ->
        case Map.fetch(seen, test.id) do
          {:ok, count} -> {%{test | id: duplicate_id(test.id, count + 1)}, Map.put(seen, test.id, count + 1)}
          :error -> {test, Map.put(seen, test.id, 1)}
        end
      end)

    tests
  end

  defp duplicate_id(<<file_id::binary-size(21), _rest::binary>> = id, count),
    do: file_id <> binary_part(TestInfo.calculate_sha1("#{id}\x1e#{count}"), 0, 20)

  defp file_suites(tests) do
    for {file, tests} <- tests |> Enum.group_by(& &1.file) |> Enum.sort_by(&elem(&1, 0)) do
      {described, plain} = Enum.split_with(tests, & &1.describe)

      describes =
        for {{title, line}, tests} <- Enum.group_by(described, & &1.describe) do
          location = %{file: hd(tests).location.file, line: line, column: 0}
          %{type: :describe, title: title, location: location, entries: Enum.sort_by(tests, & &1.location.line)}
        end

      location = %{file: hd(tests).location.file, line: 0, column: 0}
      entries = Enum.sort_by(plain ++ describes, & &1.location.line)
      %{type: :file, title: file, location: location, entries: entries}
    end
  end

  @doc "An ExUnit timeout in ms, `0` for none (`:infinity`), as upstream's."
  def timeout(timeout) when is_integer(timeout), do: timeout
  def timeout(_infinity), do: 0
end
