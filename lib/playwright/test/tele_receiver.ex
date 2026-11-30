# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.TeleReceiver do
  @upstream "packages/playwright/src/isomorphic/teleReceiver.ts"
  @moduledoc """
  Port of `#{@upstream}`'s `TeleReporterReceiver`: the reporter API's suite and results rebuilt
  from the events of a blob report (`report.jsonl`, decoded JSON with string keys), for the
  reporters of `Playwright.Test.MergeReports`. `this` is the receiver's state.

  The suite is `Playwright.Test.Report`'s (maps with atom keys), its tests `outcome` computed
  (`compute_test_case_outcome/1`). The reporters are `{module, state}` pairs whose module takes
  the reporter API's calls this receiver makes (`on_configure/2`, `on_begin/2`, `on_error/2`,
  `on_end/2`, `on_exit/1`, `on_report_configure/2`, `on_report_end/2`; the others it doesn't
  call: these reporters read the suite at its end).

  Deviations: the suite is a value, so the reporters' `on_begin` comes with the suite as the
  `onEnd` event finds it, results included, right before their `on_end` (upstream's reporters
  hold the suite, which its later events fill in); an attachment's `body` is the binary of its
  `base64`.
  """

  # class TeleReporterReceiver

  # constructor
  @doc false
  def new(reporters, options \\ %{}) do
    %{
      isListing: false,
      _rootSuite: [],
      _options: options,
      _reporter: reporters,
      _tests: %{},
      _rootDir: nil,
      _config: nil,
      # Elixir only: the `Multiplexer`'s `_hasReporterErrors` (`reporters/3`).
      _hasReporterErrors: false
    }
  end

  # reset  -- not ported: watch mode

  @doc false
  def dispatch(this, message) do
    %{"method" => method} = message
    params = message["params"]

    case method do
      "onConfigure" ->
        _on_configure(this, params["config"])

      "onProject" ->
        _on_project(this, params["project"])

      "onBegin" ->
        _on_begin(this)

      "onTestBegin" ->
        _on_test_begin(this, params["testId"], params["result"])

      "onTestEnd" ->
        _on_test_end(this, params["test"], params["result"])

      "onStepBegin" ->
        _on_step_begin(this, params["testId"], params["resultId"], params["step"])

      "onAttach" ->
        _on_attach(this, params["testId"], params["resultId"], params["attachments"])

      "onStepEnd" ->
        _on_step_end(this, params["testId"], params["resultId"], params["step"])

      "onError" ->
        _on_error(this, params["error"], params["workerInfo"])

      "onStdIO" ->
        _on_std_io(this, params["type"], params["testId"], params["resultId"], params["data"], params["isBase64"])

      "onEnd" ->
        _on_end(this, params["result"])

      "onExit" ->
        _on_exit(this)

      # onBlobReportMetadata: the merge's.
      _other ->
        this
    end
  end

  @doc false
  def _on_configure(this, config) do
    this = %{this | _rootDir: config["rootDir"], _config: _parse_config(this, config)}
    reporters(this, &apply(&1, :on_configure, [&2, this._config]))
  end

  @doc false
  def _on_project(this, project) do
    # let projectSuite = this._options.mergeProjects ? ...  -- not ported: never merged here
    parsed = _parse_project(this, project)
    config = %{this._config | projects: this._config.projects ++ [parsed]}
    # deviation: the reporters' config is the one `onConfigure` gave them, which upstream's
    # `this._config.projects.push(parsed)` fills in: given again, with the project.
    this = reporters(%{this | _config: config}, &apply(&1, :on_configure, [&2, config]))
    project_suite = %{type: :project, title: project["name"], project: parsed, entries: []}

    {project_suite, this} =
      Enum.reduce(project["suites"], {project_suite, this}, fn suite, {parent, this} ->
        _merge_suite_into(this, suite, parent)
      end)

    %{this | _rootSuite: this._rootSuite ++ [project_suite]}
  end

  @doc false
  # deviation: the reporters' `onBegin` comes with `onEnd` (`_on_end/2`).
  def _on_begin(this), do: this

  @doc false
  def _on_test_begin(this, test_id, payload) do
    update_test(this, test_id, fn test ->
      # if (this._options.clearPreviousResultsWhenTestBegins) ...  -- not ported: watch mode
      test_result = %{
        _id: payload["id"],
        retry: payload["retry"],
        workerIndex: payload["workerIndex"],
        parallelIndex: payload["parallelIndex"],
        startTime: payload["startTime"],
        duration: -1,
        stdout: [],
        stderr: [],
        attachments: [],
        annotations: [],
        status: "skipped",
        # The top-level steps' ids, and each step by its id (`_stepMap`).
        steps: [],
        errors: [],
        _stepMap: %{}
      }

      %{test | results: test.results ++ [test_result]}
    end)
  end

  @doc false
  def _on_test_end(this, test_end_payload, payload) do
    update_test(this, test_end_payload["testId"], fn test ->
      test = %{test | timeout: test_end_payload["timeout"], expectedStatus: test_end_payload["expectedStatus"]}
      annotations = payload["annotations"] && _absolute_annotation_locations_inplace(this, payload["annotations"])

      test =
        update_result(test, payload["id"], fn result ->
          result = %{
            result
            | duration: payload["duration"],
              status: payload["status"],
              errors: result.errors ++ Enum.map(payload["errors"] || [], &test_error(this, &1))
          }

          # Attachments are only present here from legacy blobs. These override all _onAttach events
          result =
            if payload["attachments"],
              do: %{result | attachments: _parse_attachments(this, payload["attachments"])},
              else: result

          if annotations, do: %{result | annotations: annotations}, else: result
        end)

      if annotations, do: %{test | annotations: annotations}, else: test
    end)
  end

  @doc false
  def _on_step_begin(this, test_id, result_id, payload) do
    update_test(this, test_id, fn test ->
      update_result(test, result_id, fn result ->
        parent_step_id = payload["parentStepId"]
        parent_step = parent_step_id && result._stepMap[parent_step_id]
        location = _absolute_location(this, payload["location"])

        step = %{
          title: payload["title"],
          subtitle: payload["subtitle"],
          category: payload["category"],
          params: payload["params"],
          location: location,
          startTime: payload["startTime"],
          duration: -1,
          steps: [],
          error: nil,
          _endPayload: nil
        }

        step_map = Map.put(result._stepMap, payload["id"], step)

        if parent_step do
          %{result | _stepMap: Map.update!(step_map, parent_step_id, &%{&1 | steps: &1.steps ++ [payload["id"]]})}
        else
          %{result | _stepMap: step_map, steps: result.steps ++ [payload["id"]]}
        end
      end)
    end)
  end

  @doc false
  def _on_step_end(this, test_id, result_id, payload) do
    update_test(this, test_id, fn test ->
      update_result(test, result_id, fn result ->
        step_map =
          Map.update!(result._stepMap, payload["id"], fn step ->
            %{
              step
              | _endPayload: payload,
                duration: payload["duration"],
                error: payload["error"] && test_error(this, payload["error"])
            }
          end)

        %{result | _stepMap: step_map}
      end)
    end)
  end

  @doc false
  def _on_attach(this, test_id, result_id, attachments) do
    update_test(this, test_id, fn test ->
      update_result(test, result_id, fn result ->
        attachments =
          for a <- attachments do
            %{
              name: a["name"],
              contentType: a["contentType"],
              path: a["path"],
              body: a["base64"] && Base.decode64!(a["base64"])
            }
          end

        %{result | attachments: result.attachments ++ attachments}
      end)
    end)
  end

  @doc false
  def _on_error(this, error, _worker_info) do
    # deviation: no `workerInfo`, which these reporters don't read.
    reporters(this, &apply(&1, :on_error, [&2, test_error(this, error)]))
  end

  @doc false
  def _on_std_io(this, type, test_id, result_id, data, is_base64) do
    chunk = if is_base64, do: Base.decode64!(data), else: data
    key = if type == "stdout", do: :stdout, else: :stderr

    # this._reporter.onStdOut / onStdErr  -- not ported: these reporters read the result's
    if test_id && result_id && Map.has_key?(this._tests, test_id),
      do:
        update_test(this, test_id, fn test ->
          update_result(test, result_id, &Map.update!(&1, key, fn chunks -> chunks ++ [chunk] end))
        end),
      else: this
  end

  @doc false
  def _on_end(this, result) do
    suite = %{suites: root_suites(this)}
    this = reporters(this, &apply(&1, :on_begin, [&2, suite]))
    reporters(this, &apply(&1, :on_end, [&2, as_full_result(result)]))
  end

  @doc false
  def _on_exit(this), do: reporters(this, &apply(&1, :on_exit, [&2]))

  @doc false
  def _parse_config(_this, config) do
    result = as_full_config(config)
    # if (this._options.configOverrides) ...  -- not ported: no merge config file
    result
  end

  @doc false
  def _parse_project(this, project) do
    %{
      metadata: project["metadata"],
      name: project["name"],
      outputDir: _absolute_path(this, project["outputDir"]),
      repeatEach: project["repeatEach"],
      retries: project["retries"],
      testDir: _absolute_path(this, project["testDir"]),
      testIgnore: parse_regex_patterns(project["testIgnore"]),
      testMatch: parse_regex_patterns(project["testMatch"]),
      timeout: project["timeout"],
      grep: parse_regex_patterns(project["grep"]),
      grepInvert: parse_regex_patterns(project["grepInvert"]),
      dependencies: project["dependencies"],
      teardown: project["teardown"],
      snapshotDir: _absolute_path(this, project["snapshotDir"]),
      ignoreSnapshots: project["ignoreSnapshots"] || false,
      use: project["use"]
    }
  end

  @doc false
  def _parse_attachments(_this, attachments) do
    for a <- attachments,
        do: %{
          name: a["name"],
          contentType: a["contentType"],
          path: a["path"],
          body: a["base64"] && Base.decode64!(a["base64"])
        }
  end

  @doc false
  # `{parent, this}` with `json_suite` merged into `parent`'s entries.
  def _merge_suite_into(this, json_suite, parent) do
    type = if parent.type == :project, do: :file, else: :describe
    {index, target_suite} = find_entry(parent.entries, &(is_map(&1) and &1.title == json_suite["title"]))
    target_suite = target_suite || %{type: type, title: json_suite["title"], location: nil, entries: []}
    target_suite = %{target_suite | location: _absolute_location(this, json_suite["location"])}

    {target_suite, this} =
      Enum.reduce(json_suite["entries"], {target_suite, this}, fn e, {target_suite, this} ->
        if Map.has_key?(e, "testId"),
          do: _merge_test_into(this, e, target_suite),
          else: _merge_suite_into(this, e, target_suite)
      end)

    entries = if index, do: List.replace_at(parent.entries, index, target_suite), else: parent.entries ++ [target_suite]
    {%{parent | entries: entries}, this}
  end

  @doc false
  def _merge_test_into(this, json_test, parent) do
    # let targetTest = this._options.mergeTestCases ? ...  -- not ported: never merged here
    target_test = %{
      type: :test,
      id: json_test["testId"],
      title: json_test["title"],
      location: _absolute_location(this, json_test["location"]),
      repeatEachIndex: json_test["repeatEachIndex"],
      results: [],
      expectedStatus: "passed",
      timeout: 0,
      annotations: [],
      retries: 0,
      tags: []
    }

    target_test = _update_test(this, json_test, target_test)
    this = %{this | _tests: Map.put(this._tests, target_test.id, target_test)}
    {%{parent | entries: parent.entries ++ [{:test, target_test.id}]}, this}
  end

  @doc false
  def _update_test(this, payload, test) do
    %{
      test
      | id: payload["testId"],
        location: _absolute_location(this, payload["location"]),
        retries: payload["retries"],
        tags: payload["tags"] || [],
        annotations: _absolute_annotation_locations_inplace(this, payload["annotations"] || [])
    }
  end

  @doc false
  # deviation: returns the annotations, with atom keys.
  def _absolute_annotation_locations_inplace(this, annotations) do
    for annotation <- annotations do
      %{
        type: annotation["type"],
        description: annotation["description"],
        location: annotation["location"] && _absolute_location(this, annotation["location"])
      }
    end
  end

  @doc false
  def _absolute_location(_this, nil), do: nil

  def _absolute_location(this, location),
    do: %{file: _absolute_path(this, location["file"]), line: location["line"], column: location["column"]}

  @doc false
  def _absolute_path(_this, nil), do: nil

  def _absolute_path(this, relative_path) do
    case this._options[:resolvePath] do
      nil -> this._rootDir <> "/" <> relative_path
      resolve_path -> resolve_path.(this._rootDir, relative_path)
    end
  end

  # class TeleSuite, class TeleTestCase, class TeleTestStep, class TeleTestResult  -- not ported:
  # the suite is maps (`Playwright.Test.Report`), materialized by `root_suites/1`; a test's
  # `outcome()` is `compute_test_case_outcome/1`
  # baseFullConfig  -- ported as `as_full_config/1`'s defaults
  # serializeRegexPatterns  -- ported as `Playwright.Test.TeleReporterEmitter`'s

  @doc false
  def parse_regex_patterns(patterns) do
    for p <- patterns || [] do
      case p do
        %{"s" => s} -> s
        %{"r" => %{"source" => source, "flags" => flags}} -> Playwright.RegExp.new(source, flags)
      end
    end
  end

  @doc false
  def compute_test_case_outcome(test) do
    counts =
      Enum.reduce(test.results, %{skipped: 0, did_not_run: 0, expected: 0, interrupted: 0, unexpected: 0}, fn result,
                                                                                                              counts ->
        key =
          cond do
            result.status == "interrupted" -> :interrupted
            # Only tests "expected to be skipped" are skipped.
            result.status == "skipped" and test.expectedStatus == "skipped" -> :skipped
            # Tests that were expected to run, but were skipped are "did not run".
            result.status == "skipped" -> :did_not_run
            # Either passed and expected to pass, or failed and expected to fail.
            result.status == test.expectedStatus -> :expected
            true -> :unexpected
          end

        Map.update!(counts, key, &(&1 + 1))
      end)

    cond do
      # all results were skipped or interrupted
      counts.expected == 0 and counts.unexpected == 0 -> "skipped"
      # no failures, just expected+skipped
      counts.unexpected == 0 -> "expected"
      # only failures
      counts.expected == 0 and counts.skipped == 0 -> "unexpected"
      # expected+unexpected or skipped+unexpected
      true -> "flaky"
    end
  end

  @doc false
  def as_full_result(result),
    do: %{status: result["status"], startTime: result["startTime"], duration: result["duration"]}

  @doc false
  # `{ ...baseFullConfig, ...config }`: what of `baseFullConfig` the reporters here read.
  def as_full_config(config) do
    %{
      rootDir: config["rootDir"] || "",
      version: config["version"] || "",
      workers: config["workers"] || 0,
      maxFailures: config["maxFailures"] || 0,
      metadata: config["metadata"] || %{},
      shard: config["shard"] && %{current: config["shard"]["current"], total: config["shard"]["total"]},
      tags: config["tags"] || [],
      globalTimeout: config["globalTimeout"] || 0,
      projects: []
    }
  end

  @doc false
  # Elixir only: the reporters' calls, each reporter's state updated, as upstream's `Multiplexer`
  # (`reporters/multiplexer.ts`) makes them: a reporter that raises keeps its state, the others
  # still get the call, and `_wrap` notes `_hasReporterErrors` and passes the error to every
  # reporter's `onError` (not again for an error there: `redispatch` `false`).
  def reporters(this, call, redispatch \\ true) do
    {reporters, errors} =
      Enum.map_reduce(this._reporter, [], fn {module, state}, errors ->
        try do
          {{module, call.(module, state)}, errors}
        catch
          kind, reason -> {{module, state}, errors ++ [serialize_error(kind, reason, __STACKTRACE__)]}
        end
      end)

    this = %{this | _reporter: reporters, _hasReporterErrors: this._hasReporterErrors or errors != []}

    if redispatch,
      do: Enum.reduce(errors, this, fn error, this -> reporters(this, &apply(&1, :on_error, [&2, error]), false) end),
      else: this
  end

  # `serializeError(e)`: its `message` and `stack`.
  defp serialize_error(kind, reason, stacktrace) do
    %{
      message: Exception.format_banner(kind, reason, stacktrace),
      stack: Exception.format(kind, reason, stacktrace),
      location: nil
    }
  end

  defp update_test(this, test_id, fun) do
    case this._tests do
      %{^test_id => test} -> %{this | _tests: %{this._tests | test_id => fun.(test)}}
      _ -> this
    end
  end

  defp update_result(test, result_id, fun) do
    %{test | results: Enum.map(test.results, &if(&1._id == result_id, do: fun.(&1), else: &1))}
  end

  defp find_entry(entries, fun) do
    case Enum.find_index(entries, fun) do
      nil -> {nil, nil}
      index -> {index, Enum.at(entries, index)}
    end
  end

  # A `TestError` with atom keys: its `message` (or `value`), `stack`, `location`.
  defp test_error(_this, error) do
    location = error["location"]

    %{
      message: error["message"] || error["value"],
      stack: error["stack"],
      location: location && %{file: location["file"], line: location["line"], column: location["column"]}
    }
  end

  # The project suites with their tests and results, as the reporter API has them.
  defp root_suites(this), do: Enum.map(this._rootSuite, &materialize(this, &1))

  defp materialize(this, {:test, id}) do
    test = this._tests[id]
    test = %{test | results: Enum.map(test.results, &materialize_result/1)}
    Map.put(test, :outcome, rerun_outcome(test, compute_test_case_outcome(test)))
  end

  defp materialize(this, %{type: :project} = suite) do
    entries = Enum.map(suite.entries, &materialize(this, &1))
    suite |> Map.delete(:entries) |> Map.put(:suites, entries)
  end

  defp materialize(this, suite), do: %{suite | entries: Enum.map(suite.entries, &materialize(this, &1))}

  # Elixir only: a blob of `Playwright.Test.BlobFormatter` under `mix test --failed` holds the
  # rerun's result alone (`retry` 1), and a test passing there is `flaky`, as the native reporters
  # have it (`Playwright.Test.GitHubFormatter.outcome/2`). An upstream blob holds every retry from
  # 0: its outcome stays upstream's.
  defp rerun_outcome(%{results: [_ | _] = results}, "expected") do
    if Enum.all?(results, &((&1.retry || 0) >= 1)), do: "flaky", else: "expected"
  end

  defp rerun_outcome(_test, outcome), do: outcome

  defp materialize_result(result) do
    steps = Enum.map(result.steps, &materialize_step(result, &1))
    result |> Map.drop([:_stepMap]) |> Map.put(:steps, steps)
  end

  defp materialize_step(result, id) do
    step = result._stepMap[id]
    end_payload = step._endPayload || %{}

    %{
      step
      | steps: Enum.map(step.steps, &materialize_step(result, &1))
    }
    |> Map.delete(:_endPayload)
    |> Map.merge(%{
      attachments:
        for(index <- end_payload["attachments"] || [], a = Enum.at(result.attachments, index), a != nil, do: a),
      annotations: for(a <- end_payload["annotations"] || [], do: %{type: a["type"], description: a["description"]})
    })
  end
end
