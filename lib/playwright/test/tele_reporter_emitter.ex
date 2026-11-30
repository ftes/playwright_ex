# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.TeleReporterEmitter do
  @upstream "packages/playwright/src/reporters/teleEmitter.ts"
  @moduledoc """
  Port of `#{@upstream}`: the reporter API's events as JSON messages (`isomorphic/teleReceiver.ts`'s
  `JsonEvent`s), which `Playwright.Test.BlobFormatter` writes to its `report.jsonl`. `this`
  holds the messages, newest first (upstream's `_messageSink`, `messages/1` in order).

  The suite is the reporter API's of `Playwright.Test.Report` (maps). Deviation: upstream keeps
  a result's and a step's guid on the object (`_idSymbol`); here `on_test_begin/3` and
  `on_step_begin/4` take them in the maps' `_id` (and a step's parent's in `_parent_id`), which
  the caller assigns (`replay/2`), as the maps are values.
  """

  # constructor
  @doc false
  def new(options \\ %{}) do
    %{
      _messages: [],
      _rootDir: nil,
      _emitterOptions: options,
      _resultKnownAttachmentCounts: %{},
      # Elixir only: the module whose `_serialize_attachments/2` serializes the attachments
      # (upstream's override in `BlobReporter`), and its state.
      _impl: __MODULE__
    }
  end

  @doc false
  # The messages, in order.
  def messages(this), do: Enum.reverse(this._messages)

  defp sink(this, message), do: %{this | _messages: [message | this._messages]}

  @doc false
  def version(_this), do: "v2"

  @doc false
  def on_configure(this, config) do
    this = %{this | _rootDir: config.rootDir}
    sink(this, %{method: "onConfigure", params: %{config: _serialize_config(this, config)}})
  end

  @doc false
  def on_begin(this, suite) do
    projects = Enum.map(suite.suites, &_serialize_project(this, &1))
    this = Enum.reduce(projects, this, &sink(&2, %{method: "onProject", params: %{project: &1}}))
    sink(this, %{method: "onBegin"})
  end

  @doc false
  def on_test_begin(this, test, result) do
    # (result as any)[this._idSymbol] = createGuid();  -- the caller's `_id`
    sink(this, %{method: "onTestBegin", params: %{testId: test.id, result: _serialize_result_start(this, result)}})
  end

  @doc false
  def on_test_end(this, test, result) do
    test_end = %{testId: test.id, expectedStatus: test.expectedStatus, timeout: test.timeout, annotations: []}
    this = _send_new_attachments(this, result, test.id)
    this = sink(this, %{method: "onTestEnd", params: %{test: test_end, result: _serialize_result_end(this, result)}})
    %{this | _resultKnownAttachmentCounts: Map.delete(this._resultKnownAttachmentCounts, result._id)}
  end

  @doc false
  def on_step_begin(this, test, result, step) do
    # (step as any)[this._idSymbol] = createGuid();  -- the caller's `_id`
    sink(this, %{
      method: "onStepBegin",
      params: %{testId: test.id, resultId: result._id, step: _serialize_step_start(this, step)}
    })
  end

  @doc false
  def on_step_end(this, test, result, step) do
    # Create synthetic onAttach event so we serialize the entire attachment along with the step
    this = _send_new_attachments(this, result, test.id)

    sink(this, %{
      method: "onStepEnd",
      params: %{testId: test.id, resultId: result._id, step: _serialize_step_end(this, step, result)}
    })
  end

  @doc false
  def on_error(this, error, worker_info \\ nil) do
    sink(this, %{
      method: "onError",
      params: %{
        error: error,
        workerInfo:
          worker_info &&
            %{
              workerIndex: worker_info.workerIndex,
              parallelIndex: worker_info.parallelIndex,
              projectName: worker_info.project.name
            }
      }
    })
  end

  @doc false
  def on_std_out(this, chunk, test \\ nil, result \\ nil), do: _on_std_io(this, "stdout", chunk, test, result)

  @doc false
  def on_std_err(this, chunk, test \\ nil, result \\ nil), do: _on_std_io(this, "stderr", chunk, test, result)

  @doc false
  # deviation: a chunk is a binary, sent as text when it is UTF-8 (JS's string), else base64 (a
  # `Buffer`).
  def _on_std_io(this, type, chunk, test, result) do
    if this._emitterOptions[:omitOutput] do
      this
    else
      is_base64 = not String.valid?(chunk)
      data = if is_base64, do: Base.encode64(chunk), else: chunk

      sink(this, %{
        method: "onStdIO",
        params: %{testId: test && test.id, resultId: result && result._id, type: type, data: data, isBase64: is_base64}
      })
    end
  end

  @doc false
  def on_end(this, result) do
    result_payload = %{status: result.status, startTime: result.startTime, duration: result.duration}
    sink(this, %{method: "onEnd", params: %{result: result_payload}})
  end

  @doc false
  def prints_to_stdio(_this), do: false

  @doc false
  def _serialize_config(this, config) do
    %{
      configFile: _relative_path(this, config[:configFile]),
      globalTimeout: config[:globalTimeout] || 0,
      maxFailures: config[:maxFailures] || 0,
      metadata: config[:metadata] || %{},
      rootDir: config.rootDir,
      shard: config[:shard],
      version: config[:version] || "",
      workers: config[:workers] || 0,
      globalSetup: config[:globalSetup],
      globalTeardown: config[:globalTeardown],
      tags: config[:tags] || [],
      webServer: config[:webServer],
      failOnFlakyTests: config[:failOnFlakyTests] || false
    }
  end

  @doc false
  def _serialize_project(this, suite) do
    project = suite.project

    %{
      metadata: project[:metadata] || %{},
      name: project.name,
      outputDir: _relative_path(this, project[:outputDir]),
      repeatEach: project[:repeatEach] || 1,
      retries: project[:retries] || 0,
      testDir: _relative_path(this, project[:testDir]),
      testIgnore: serialize_regex_patterns(project[:testIgnore] || []),
      testMatch: serialize_regex_patterns(project[:testMatch] || []),
      timeout: project[:timeout] || 0,
      suites: Enum.map(suite.suites, &_serialize_suite(this, &1)),
      grep: serialize_regex_patterns(project[:grep] || [~r/.*/]),
      grepInvert: serialize_regex_patterns(project[:grepInvert] || []),
      dependencies: project[:dependencies] || [],
      snapshotDir: _relative_path(this, project[:snapshotDir]),
      teardown: project[:teardown],
      ignoreSnapshots: if(project[:ignoreSnapshots], do: true),
      use: _serialize_project_use_options(this, project[:use] || %{})
    }
  end

  @doc false
  def _serialize_project_use_options(_this, use), do: %{testIdAttribute: use[:testIdAttribute]}

  @doc false
  def _serialize_suite(this, suite) do
    %{
      title: suite.title,
      location: _relative_location(this, suite[:location]),
      entries:
        Enum.map(suite.entries, fn
          %{type: :test} = e -> _serialize_test(this, e)
          e -> _serialize_suite(this, e)
        end)
    }
  end

  @doc false
  def _serialize_test(this, test) do
    %{
      testId: test.id,
      title: test.title,
      location: _relative_location(this, test.location),
      retries: test.retries,
      tags: test.tags,
      repeatEachIndex: test.repeatEachIndex,
      annotations: _relative_annotation_locations(this, test.annotations)
    }
  end

  @doc false
  def _serialize_result_start(_this, result) do
    %{
      id: result._id,
      retry: result.retry,
      workerIndex: result.workerIndex,
      parallelIndex: result.parallelIndex,
      startTime: result.startTime
    }
  end

  @doc false
  def _serialize_result_end(this, result) do
    %{
      id: result._id,
      duration: result.duration,
      status: result.status,
      errors: result.errors,
      annotations: if(result.annotations != [], do: _relative_annotation_locations(this, result.annotations))
    }
  end

  @doc false
  def _send_new_attachments(this, result, test_id) do
    # Track whether this step (or something else since the last step) has added attachments and send them
    known_attachment_count = Map.get(this._resultKnownAttachmentCounts, result._id, 0)

    this =
      if length(result.attachments) > known_attachment_count do
        {this, attachments} =
          this._impl._serialize_attachments(this, Enum.drop(result.attachments, known_attachment_count))

        sink(this, %{method: "onAttach", params: %{testId: test_id, resultId: result._id, attachments: attachments}})
      else
        this
      end

    %{
      this
      | _resultKnownAttachmentCounts: Map.put(this._resultKnownAttachmentCounts, result._id, length(result.attachments))
    }
  end

  @doc false
  # `this` too, which an override changes (`BlobReporter`'s files to add).
  def _serialize_attachments(this, attachments) do
    {this,
     for a <- attachments do
       {body, rest} = Map.pop(a, :body)
       # There is no Buffer in the browser, so there is no point in sending the data there.
       Map.put(rest, :base64, if(body && !this._emitterOptions[:omitBuffers], do: Base.encode64(body)))
     end}
  end

  @doc false
  def _serialize_step_start(this, step) do
    %{
      id: step._id,
      parentStepId: step[:_parent_id],
      title: step.title,
      subtitle: step[:subtitle],
      category: step.category,
      params: step[:params],
      startTime: step.startTime,
      location: _relative_location(this, step[:location])
    }
  end

  @doc false
  def _serialize_step_end(this, step, result) do
    attachments = step[:attachments] || []
    annotations = step[:annotations] || []

    %{
      id: step._id,
      duration: step.duration,
      error: step.error,
      attachments:
        if(attachments != [],
          do: Enum.map(attachments, fn a -> Enum.find_index(result.attachments, &(&1 == a)) || -1 end)
        ),
      annotations: if(annotations != [], do: _relative_annotation_locations(this, annotations))
    }
  end

  @doc false
  def _relative_annotation_locations(this, annotations) do
    for annotation <- annotations,
        do: Map.put(annotation, :location, annotation[:location] && _relative_location(this, annotation.location))
  end

  @doc false
  def _relative_location(_this, nil), do: nil
  def _relative_location(this, location), do: %{location | file: _relative_path(this, location.file)}

  @doc false
  def _relative_path(_this, absolute_path) when absolute_path in [nil, ""], do: absolute_path
  def _relative_path(this, absolute_path), do: Path.relative_to(absolute_path, this._rootDir, force: true)

  # isomorphic/teleReceiver.ts `serializeRegexPatterns`.
  defp serialize_regex_patterns(patterns) do
    for pattern <- List.wrap(patterns) do
      case pattern do
        %Regex{} ->
          %{r: %{source: Regex.source(pattern), flags: Playwright.RegExp.flags(Playwright.RegExp.new(pattern))}}

        string ->
          %{s: string}
      end
    end
  end

  @doc false
  # Elixir only: the events of the tests of `suite` (`Playwright.Test.Report`'s), each result's
  # with its steps and stdout, as the runner reports them while it runs: `onTestBegin`, each
  # step's `onStepBegin` and `onStepEnd`, `onStdIO` and `onTestEnd`. Assigns the result and step
  # guids (`_idSymbol`).
  def replay(this, suite) do
    for project <- suite.suites, test <- all_tests(project), result <- test.results, reduce: this do
      this ->
        result = Map.put(result, :_id, guid())
        {steps, _} = assign_step_ids(result.steps, nil)
        this = on_test_begin(this, test, result)
        this = Enum.reduce(steps, this, &replay_step(&2, test, result, &1))
        this = Enum.reduce(result.stdout, this, &on_std_out(&2, &1, test, result))
        this = Enum.reduce(result.stderr, this, &on_std_err(&2, &1, test, result))
        on_test_end(this, test, result)
    end
  end

  defp replay_step(this, test, result, step) do
    this = on_step_begin(this, test, result, step)
    this = Enum.reduce(step.steps, this, &replay_step(&2, test, result, &1))
    on_step_end(this, test, result, step)
  end

  defp assign_step_ids(steps, parent_id) do
    Enum.map_reduce(steps, nil, fn step, acc ->
      id = guid()
      {children, _} = assign_step_ids(step.steps, id)
      {Map.merge(step, %{_id: id, _parent_id: parent_id, steps: children}), acc}
    end)
  end

  defp all_tests(suite) do
    Enum.flat_map(suite[:entries] || suite[:suites] || [], fn
      %{type: :test} = test -> [test]
      suite -> all_tests(suite)
    end)
  end

  # utils/crypto.ts `createGuid`.
  defp guid, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
end
