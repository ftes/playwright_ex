# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.JSONFormatter do
  @upstream "packages/playwright/src/reporters/json.ts"
  @moduledoc """
  Playwright Test's `json` reporter as an ExUnit formatter: one JSON report of the run, written
  when the suite finishes. It prints nothing else, so it runs next to `ExUnit.CLIFormatter`:

      mix test --formatter ExUnit.CLIFormatter --formatter Playwright.Test.JSONFormatter

  `--formatter` replaces the configured formatters, so name `ExUnit.CLIFormatter` too. Or add it
  in `test/test_helper.exs`:

      ExUnit.start(formatters: [ExUnit.CLIFormatter, Playwright.Test.JSONFormatter])

  The report goes to the first of:

    * `PLAYWRIGHT_JSON_OUTPUT_FILE`, a path;
    * `config :playwright, :test, json_output_file: "test-results/results.json"`, upstream's
      `reporter: [['json', { outputFile }]]`;
    * `PLAYWRIGHT_JSON_OUTPUT_NAME` in `PLAYWRIGHT_JSON_OUTPUT_DIR` (default: the working
      directory);
    * else standard output, as upstream's without an output file.

  Relative paths are relative to the working directory. The report's strings must be valid UTF-8:
  a binary that isn't (in a failure's message, a step's title) raises at the suite's end. Next to
  `ExUnit.CLIFormatter`, a report on standard output is mixed with its output: there, run the
  formatter on its own, or set an output file.

  The report has upstream's `JSONReport` shape: `config`, `suites` (a suite per test file
  relative to `test/`, the `rootDir`, with a suite per `describe`), each with its `specs` (a
  test, its `tests` one per project of `parameterize:`), each test's `results`, `errors` (a
  failed `setup_all`) and `stats`. A result has its `status` (`passed`, `failed`, `timedOut`,
  `skipped`), `duration` (ms, ExUnit's time of the test and its setup), `errors` (ExUnit's text
  of each failure, without its header, and its location in your code), `error` (the first, as
  upstream's `TestError`: `message` and `stack`, or `value` for an exit or throw), `steps`
  (those of `Playwright.Test.step/2,3`, nested), `retry` and `attachments`: upstream's
  `name`, `contentType` and `path` (absolute) or `body` (base64), the `Playwright.Test.attach/2`
  ones and the artifacts' (`trace`, `screenshot`, `video`, `error-context`), complete when ExUnit
  reports the test. A test not run after a failed `setup_all` has no results; an excluded one is
  left out.

      # Each test's status and trace (a describe's specs are in its file suite's `suites`).
      report = JSON.decode!(File.read!("test-results/results.json"))

      for file <- report["suites"], suite <- [file | file["suites"] || []], spec <- suite["specs"],
          test <- spec["tests"], result <- test["results"],
          %{"name" => "trace", "path" => path} <- result["attachments"],
          do: {spec["title"], result["status"], path}

  A test of a module without `use Playwright.Test` has ExUnit's fields only: no steps or
  attachments, and its start time is its end (after its `on_exit` callbacks) less its duration.

  ExUnit has no retries in a run: `retry` is 1 under `mix test --failed`, as
  `Playwright.Test.info/0`'s, and a test passing there is `flaky`, as in
  `Playwright.Test.GitHubFormatter`. A test's and its result's `annotations` are those of
  `Playwright.Test.annotate/1` and `Playwright.Test.fail/2` (without their `location`); a test of
  `fail/2` has `expectedStatus` `failed`, and its result is its body's, as upstream's: `passed`
  without errors when ExUnit failed it as an unexpected pass, `failed` with the body's errors when
  ExUnit passed it. A result's `stdout` is the test's (see "Output" in `Playwright.Test`), each
  chunk a `text`, or a `buffer` (base64) if it isn't UTF-8. Not ported: `stderr` is empty (never
  captured), `tags` too (ExUnit's tags aren't Playwright's); the results have no `workerIndex`,
  `parallelIndex` or `shardIndex` (ExUnit runs modules, not workers); the `config` has only
  `rootDir`, `version`, `workers`, `maxFailures`, `preserveOutput`, `reportSlowTests`,
  `metadata` and the projects the tests ran in (without `testIgnore` and `testMatch`).

  Ported from upstream's `#{@upstream}`.
  """

  # Port of upstream's `JSONReporter` (`@upstream`), with `JSONReport`'s
  # types (`packages/playwright/types/testReporter.d.ts`) and what it uses of `reporters/base.ts`
  # (`resolveOutputFile`). `this` is the GenServer's state. A test's Playwright fields come from
  # `Playwright.Test`'s end of the test, in its `on_exit` (`put_result/4`), which ExUnit runs
  # before it reports the test: a row of this formatter's table, which it takes on
  # `test_finished`.

  use GenServer

  alias Playwright.Test.GitHubFormatter
  alias Playwright.Test.Options
  alias Playwright.Test.TestInfo

  @doc false
  # Whether a JSON formatter runs (its table exists), for `Playwright.Test` to keep a test's
  # steps and result.
  def listening?, do: :ets.whereis(__MODULE__) != :undefined

  @doc false
  # The end of the registered test `test` (`Playwright.Test.__finish__/2`): its `status`
  # (`Playwright.Test.info/1`'s), `attachments` (`Playwright.Test.TestInfo.attachments/1`) and
  # `steps` (`TestInfo.take_steps/1`), for its `test_finished`, and its `failures`
  # (`Playwright.Test.Results.result/2`'s), the errors of a test of `Playwright.Test.fail/2` that
  # ExUnit passed.
  def put_result(test, status, attachments, steps, failures \\ [], stdout \\ []) do
    if listening?() do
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

      :ets.insert(__MODULE__, {test.report_key, result})
    end

    :ok
  rescue
    # The formatter stopped meanwhile.
    ArgumentError -> :ok
  end

  # constructor
  @impl true
  def init(opts) do
    # Test only, undocumented: another table, for a formatter a test starts while the run's has
    # the default one (which `listening?/0` and `put_result/4` use).
    table = :ets.new(Keyword.get(opts, :json_formatter_table, __MODULE__), [:named_table, :public, :set])
    config = Options.config()

    {:ok,
     %{
       table: table,
       resolved_output_file: resolve_output_file(config.json_output_file),
       # onConfigure: `config`, what of it the report has.
       config: config,
       max_failures: opts[:max_failures],
       timeout: if(opts[:trace], do: :infinity, else: opts[:timeout]),
       # Elixir only: the run's `result.retry`, and the deps for the errors' locations, as
       # `Playwright.Test.GitHubFormatter`'s.
       retry: TestInfo.retry(opts[:only_test_ids]),
       deps: Keyword.get_lazy(opts, :json_formatter_deps, &GitHubFormatter.deps/0),
       # onBegin: the suite, here its tests as ExUnit reports them (newest first).
       tests: [],
       # onError
       errors: [],
       start_time: System.os_time(:millisecond)
     }}
  end

  # version, printsToStdio  -- not ported: ExUnit runs only the formatters it is given
  # onConfigure  -- ported as `init/1`'s `config`
  # onBegin  -- ported as the `test_finished` events, which collect the run's tests (`tests`)

  @impl true
  def handle_cast({:suite_started, _opts}, this), do: {:noreply, %{this | start_time: System.os_time(:millisecond)}}

  # Elixir only: an excluded test is not part of the run, as upstream's filtered-out test.
  def handle_cast({:test_finished, %ExUnit.Test{state: {:excluded, _}}}, this), do: {:noreply, this}

  def handle_cast({:test_finished, %ExUnit.Test{} = test}, this) do
    result =
      case :ets.take(this.table, {test.module, test.name, test.parameters}) do
        [{_key, result}] -> result
        [] -> nil
      end

    # Elixir only: the end of a test without `Playwright.Test`'s start, for its `startTime`: after
    # its `on_exit` callbacks, which ExUnit runs before it reports the test.
    {:noreply, %{this | tests: [{test, result, System.os_time(:millisecond)} | this.tests]}}
  end

  # A failed `setup_all`, as upstream's failed global setup.
  def handle_cast({:module_finished, %ExUnit.TestModule{state: {:failed, failures}} = module}, this),
    do: {:noreply, on_error(this, GitHubFormatter.format_error({module, failures}))}

  def handle_cast({:suite_finished, times_us}, this) do
    on_end(this, times_us)
    {:noreply, this}
  end

  def handle_cast(_event, this), do: {:noreply, this}

  defp on_error(this, error), do: %{this | errors: this.errors ++ [error]}

  defp on_end(this, times_us), do: output_report(_serialize_report(this, times_us), this.resolved_output_file)

  defp _serialize_report(this, times_us) do
    tests =
      this.tests
      |> Enum.reverse()
      |> Enum.map(fn {test, result, end_time} -> serialize_test_entry(this, test, result, end_time) end)

    %{
      config: %{
        # ...removePrivateFields(this.config): what maps to ExUnit and `config :playwright, :test`.
        rootDir: TestInfo.test_dir(),
        version: Playwright.Driver.version(),
        workers: this.config.workers,
        maxFailures: if(this.max_failures in [nil, :infinity], do: 0, else: this.max_failures),
        preserveOutput: this.config.preserve_output |> to_string() |> String.replace("_", "-"),
        reportSlowTests: report_slow_tests(this.config.report_slow_tests),
        metadata: %{},
        projects:
          for name <- projects(tests) do
            %{
              outputDir: Path.expand(this.config.output_dir),
              repeatEach: 1,
              # ExUnit has no retries in a run.
              retries: 0,
              metadata: %{},
              id: name,
              name: name,
              testDir: TestInfo.test_dir(),
              # testIgnore, testMatch  -- not ported: Mix's `test_paths` and `test_pattern`
              timeout: timeout(this.timeout)
            }
          end
      },
      suites: _merge_suites(tests),
      errors: this.errors,
      stats: %{
        startTime: iso_string(this.start_time),
        # The run's duration, as ExUnit's "Finished in" (load included).
        duration: (times_us.run + (times_us[:load] || 0)) / 1000,
        expected: Enum.count(tests, &(&1.test.status == "expected")),
        skipped: Enum.count(tests, &(&1.test.status == "skipped")),
        unexpected: Enum.count(tests, &(&1.test.status == "unexpected")),
        flaky: Enum.count(tests, &(&1.test.status == "flaky"))
      }
    }
  end

  # The projects of the tests' `parameterize:` (the default project's name is `""`), in their
  # order, as the suites have them (`project_suites/1`).
  # deviation: no `config.projects`, each module has its own `parameterize:`.
  defp projects([]), do: [""]
  defp projects(tests), do: tests |> project_suites() |> Enum.map(&elem(&1, 0))

  defp report_slow_tests(false), do: :null
  defp report_slow_tests(options), do: Map.new(options)

  # Each project's file suites, the projects in their order, merged per file.
  defp _merge_suites(tests) do
    file_suites =
      for {_name, project_tests} <- project_suites(tests),
          {file, entries} <- Enum.group_by(project_tests, & &1.file),
          do: {file, _serialize_suite(file, entries)}

    file_suites
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    # deviation: the files by path, not by when they were loaded: ExUnit loads them concurrently.
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {file, suites} ->
      result = %{title: file, file: file, column: 0, line: 0, specs: []}
      Enum.reduce(suites, result, &_merge_tests_from_suite(&2, &1))
    end)
  end

  # The project suites: the tests by project, the projects in their order (`project_order`).
  defp project_suites(tests) do
    tests
    |> Enum.group_by(&elem(&1.project_order, 1))
    |> Enum.sort_by(fn {_name, project_tests} -> project_tests |> Enum.map(& &1.project_order) |> Enum.min() end)
  end

  # _relativeLocation  -- ported as the test's `file` in `serialize_test_entry/4`

  defp _location_matches(s1, s2), do: s1.file == s2.file and s1.line == s2.line and s1.column == s2.column

  defp _merge_tests_from_suite(to, from) do
    to =
      Enum.reduce(from[:suites] || [], to, fn from_suite, to ->
        case find_matching(to[:suites] || [], from_suite) do
          nil -> Map.put(to, :suites, (to[:suites] || []) ++ [from_suite])
          index -> %{to | suites: List.update_at(to.suites, index, &_merge_tests_from_suite(&1, from_suite))}
        end
      end)

    Enum.reduce(from.specs, to, fn spec, to ->
      case find_matching(to.specs, spec) do
        nil -> %{to | specs: to.specs ++ [spec]}
        index -> %{to | specs: List.update_at(to.specs, index, &%{&1 | tests: &1.tests ++ spec.tests})}
      end
    end)
  end

  # The index of `list`'s suite or spec of `entry`'s title and location (`find`), else `nil`.
  defp find_matching(list, entry),
    do: Enum.find_index(list, &(&1.title == entry.title and _location_matches(&1, entry)))

  # A file's suite in one project: its tests (by line) and a suite per
  # `describe` (by line), each with its tests.
  defp _serialize_suite(file, entries) do
    {tests, described} = Enum.split_with(entries, &(&1.describe == nil))

    suites =
      described
      |> Enum.group_by(& &1.describe)
      |> Enum.sort_by(fn {{_title, line}, _entries} -> line end)
      |> Enum.map(fn {{title, line}, entries} ->
        %{title: title, file: file, line: line, column: 0, specs: serialize_test_specs(entries)}
      end)

    %{
      title: file,
      file: file,
      line: 0,
      column: 0,
      specs: serialize_test_specs(tests),
      suites: if(suites != [], do: suites)
    }
  end

  defp serialize_test_specs(entries), do: entries |> Enum.sort_by(& &1.line) |> Enum.map(&_serialize_test_spec/1)

  defp _serialize_test_spec(entry),
    do: %{
      title: entry.title,
      ok: entry.ok,
      # test.tags  -- not ported: ExUnit's tags are not Playwright's `@tag`s
      tags: [],
      tests: [entry.test],
      id: entry.id,
      file: entry.file,
      line: entry.line,
      column: 0
    }

  # A test, with what its spec and suites need: its `file` (`_relativeLocation`), `describe`
  # (`{title, line}`, or `nil`), `title`, `line`, `ok`, `id` and `project_order` (its project's
  # place in `parameterize:`, the default project of a module without it first, then its name).
  defp serialize_test_entry(this, test, result, end_time) do
    # `test.titlePath()`: the file, the describe block, the test.
    [_file | titles] = TestInfo.title_path(Map.put(test.tags, :test, test.name))
    file = Path.relative_to(Path.expand(test.tags.file), TestInfo.test_dir(), force: true)
    project_name = TestInfo.project_name(test.parameters)
    outcome = GitHubFormatter.outcome(this, test)

    %{
      file: file,
      describe: if(describe = test.tags[:describe], do: {describe, test.tags[:describe_line] || 0}),
      title: List.last(titles),
      line: test.tags.line,
      # `test.ok()`
      ok: outcome != :unexpected,
      id: test_id(file, titles, project_name),
      project_order: {TestInfo.parameters_index(test.module, test.parameters) || -1, project_name},
      test: _serialize_test(this, test, result, end_time, project_name, outcome)
    }
  end

  # suiteUtils.ts `bindFileSuiteToProject`'s `test.id`.
  defp test_id(file, titles, project_id) do
    file_id = binary_part(TestInfo.calculate_sha1(file), 0, 20)
    test_id_expression = "[project=#{project_id}]#{file}\x1e#{Enum.join(titles, "\x1e")}"
    file_id <> "-" <> binary_part(TestInfo.calculate_sha1(test_id_expression), 0, 20)
  end

  defp _serialize_test(this, test, result, end_time, project_name, outcome) do
    %{
      timeout: timeout(if(result, do: result.timeout, else: Options.ex_unit_timeout(test.tags))),
      # The last result's (`dispatcher.ts`): its tags'.
      annotations: annotations(test),
      expectedStatus: expected_status(test),
      projectId: project_name,
      projectName: project_name,
      # A test not run after a failed `setup_all` has no result, as upstream's did-not-run test.
      results:
        if(match?({:invalid, _}, test.state), do: [], else: [_serialize_test_result(this, test, result, end_time)]),
      status: Atom.to_string(outcome)
    }
  end

  defp _serialize_test_result(this, test, result, end_time) do
    duration = div(test.time, 1000)
    # The body's result of a test of `Playwright.Test.fail/2`, whose result ExUnit inverted.
    test = body_result(test, result)
    errors = if match?({:failed, _}, test.state), do: GitHubFormatter.format_result_failure(this, test), else: []
    error = first_error(test, errors)

    json_result = %{
      # workerIndex, parallelIndex  -- not ported: ExUnit runs modules, not workers
      status: status(test, result),
      duration: duration,
      error: error,
      errors: Enum.map(errors, &_serialize_error/1),
      stdout: Enum.map(result[:stdout] || [], &stdio_entry/1),
      # deviation: stderr is never captured (`Playwright.Test.Stdio`).
      stderr: [],
      retry: result[:retry] || this.retry,
      steps: serialize_test_steps(result[:steps]),
      # Without `Playwright.Test`'s start, its end (after `on_exit`) less its duration.
      startTime: iso_string(result[:start_time] || end_time - duration),
      annotations: annotations(test),
      attachments:
        for a <- result[:attachments] || [] do
          %{name: a.name, contentType: a.contentType, path: a[:path], body: a[:body] && Base.encode64(a.body)}
        end
    }

    # deviation: `prepareErrorStack(stack).location` is the first formatted error's, in your code.
    if error[:stack], do: Map.put(json_result, :errorLocation, error.location), else: json_result
  end

  # `test.annotations` of a test's tags (`Playwright.Test.annotate/1`, `fail/2`), without `location`.
  defp annotations(test), do: Enum.map(Options.annotations(test.tags), &Map.take(&1, [:type, :description]))

  # `test.expectedStatus`: `skipped` (ExUnit's skip), else `failed` with a `fail` annotation.
  defp expected_status(test) do
    if match?({:skipped, _}, test.state),
      do: "skipped",
      else: test.tags |> Options.annotations() |> Options.expected_status() |> Atom.to_string()
  end

  # Elixir only: ExUnit's state of the body's result, for a test of `Playwright.Test.fail/2`, whose
  # ExUnit result is the inverse: passed (no errors, as upstream's) or failed with its failures,
  # each with ExUnit's other failures (a later `on_exit` callback's), less the inversion's own
  # "Expected to fail, but passed.". Past the timeout ExUnit's result isn't inverted.
  defp body_result(test, %{status: status, failures: failures}) when status in [:passed, :failed] do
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

  defp body_result(test, _result), do: test

  defp exunit_failures(%ExUnit.Test{state: {:failed, failures}}), do: failures
  defp exunit_failures(_test), do: []

  defp expected_to_fail?({:error, %ExUnit.AssertionError{message: "Expected to fail, but passed."}, _stack}), do: true
  defp expected_to_fail?(_failure), do: false

  # `result.status`: ExUnit's, a failure past the test's timeout `timedOut` (`Playwright.Test`'s
  # `timed_out`, or ExUnit's timeout).
  defp status(%ExUnit.Test{state: state}, result) do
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

  # `result.error`: the first failure as a `TestError` (`testInfoError`), at its location.
  defp first_error(%ExUnit.Test{state: {:failed, [failure | _]}}, [%{location: location} | _]),
    do: Map.put(TestInfo.test_info_error(failure), :location, location && Map.put(location, :column, 0))

  defp first_error(_test, _errors), do: nil

  # `formatError(nonTerminalScreen, error)`: ExUnit's text of the failure.
  defp _serialize_error(%{message: message, location: location}),
    do: %{message: message, location: location && Map.put(location, :column, 0)}

  # `result.steps.filter(s => s.category === 'test.step')`, each serialized.
  defp serialize_test_steps(steps) do
    case for(step <- steps || [], step.category == "test.step", do: step) do
      [] -> nil
      steps -> Enum.map(steps, &_serialize_test_step/1)
    end
  end

  defp _serialize_test_step(step),
    do: %{
      title: step.title,
      subtitle: step.subtitle,
      duration: step.duration,
      error: step.error,
      steps: serialize_test_steps(step.steps)
    }

  # An ExUnit timeout in ms, `0` for none (`:infinity`), as upstream's.
  defp timeout(timeout) when is_integer(timeout), do: timeout
  defp timeout(_infinity), do: 0

  # `Date.prototype.toISOString`.
  defp iso_string(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  # `JSON.stringify(report, undefined, 2)`: written to the file, or printed.
  defp output_report(report, resolved_output_file) do
    report_string = stringify(report)

    if resolved_output_file do
      File.mkdir_p!(Path.dirname(resolved_output_file))
      File.write!(resolved_output_file, report_string)
    else
      IO.puts(report_string)
    end
  end

  # `nil` is `undefined`, left out, and `:null` is `null`. Indented by `:json.format/1` (OTP 27).
  defp stringify(report) do
    report = json_value(report)
    check_utf8!(report)
    json = JSON.encode!(report)

    if Code.ensure_loaded?(:json) and function_exported?(:json, :format, 1),
      do: IO.iodata_to_binary(:json.format(:json.decode(json))),
      else: json
  end

  defp json_value(:null), do: nil

  defp json_value(%{} = map) when not is_struct(map),
    do: for({key, value} <- map, value != nil, into: %{}, do: {key, json_value(value)})

  defp json_value(list) when is_list(list), do: Enum.map(list, &json_value/1)
  defp json_value(value), do: value

  # Elixir only: a binary that isn't UTF-8 (a failure's text, a step's title, an attachment's
  # name) has no JSON string, unlike JavaScript's strings, which are always text.
  defp check_utf8!(report) do
    case invalid_binary(report, []) do
      nil ->
        :ok

      {value, path} ->
        raise "Playwright.Test.JSONFormatter: the JSON report can't be written, it has a binary " <>
                "that isn't UTF-8#{test_of(report, path)} at #{format_path(path)}, got: #{inspect(value, binaries: :as_strings)}"
    end
  end

  # The first invalid binary of `value` and its path, else `nil`.
  defp invalid_binary(binary, path) when is_binary(binary),
    do: if(String.valid?(binary), do: nil, else: {binary, Enum.reverse(path)})

  defp invalid_binary(%{} = map, path) when not is_struct(map),
    do: map |> Enum.sort() |> Enum.find_value(fn {key, value} -> invalid_binary(value, [key | path]) end)

  defp invalid_binary(list, path) when is_list(list),
    do: list |> Enum.with_index() |> Enum.find_value(fn {value, index} -> invalid_binary(value, [index | path]) end)

  defp invalid_binary(_value, _path), do: nil

  # ` in test "title" (file:line)`, of the spec the path is in.
  defp test_of(report, path) do
    {spec, _} =
      Enum.reduce(path, {nil, report}, fn key, {spec, value} ->
        value = if is_list(value), do: Enum.at(value, key), else: value[key]
        {if(key == :specs or not match?(%{title: _, line: _, tests: _}, value), do: spec, else: value), value}
      end)

    if spec, do: " in test #{inspect(spec.title)} (#{spec.file}:#{spec.line})", else: ""
  end

  defp format_path(path) do
    Enum.map_join(path, fn
      index when is_integer(index) -> "[#{index}]"
      key -> ".#{key}"
    end)
    |> String.trim_leading(".")
  end

  # `stdioEntry`. deviation: a chunk is a binary, its `text` when it is UTF-8, else its `buffer`.
  defp stdio_entry(chunk), do: if(String.valid?(chunk), do: %{text: chunk}, else: %{buffer: Base.encode64(chunk)})

  # removePrivateFields  -- ported as the fields of `config` that `_serialize_report/2` takes
  # serializePatterns  -- not ported: testIgnore, testMatch

  # base.ts `resolveOutputFile('JSON', options)`, with the working directory as `configDir`: the
  # json reporter has no `default`.
  defp resolve_output_file(output_file) do
    cond do
      file = resolve_from_env("PLAYWRIGHT_JSON_OUTPUT_FILE") ->
        file

      output_file ->
        Path.expand(output_file)

      true ->
        output_dir = resolve_from_env("PLAYWRIGHT_JSON_OUTPUT_DIR") || File.cwd!()

        case System.get_env("PLAYWRIGHT_JSON_OUTPUT_NAME") do
          report_name when report_name in [nil, ""] -> nil
          report_name -> Path.expand(report_name, output_dir)
        end
    end
  end

  # base.ts `resolveFromEnv`.
  defp resolve_from_env(name) do
    case System.get_env(name) do
      value when value in [nil, ""] -> nil
      value -> Path.expand(value)
    end
  end
end
