# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.BlobFormatter do
  @upstream "packages/playwright/src/reporters/blob.ts"
  @current_blob_report_version 2
  @moduledoc """
  Playwright Test's `blob` reporter as an ExUnit formatter: the run's results as one zip, for
  `mix playwright.merge_reports` to merge with other runs' into one report. Each partition of
  `mix test --partitions` writes one; merged, they make one HTML (and JSON) report of the whole
  suite:

      # each CI job, N its partition
      MIX_TEST_PARTITION=N mix test --partitions 4 --formatter ExUnit.CLIFormatter \\
        --formatter Playwright.Test.BlobFormatter

      # after the jobs, with their blob-report/*.zip in one folder
      mix playwright.merge_reports all-blob-reports --reporter html

  Or in `test/test_helper.exs`:

      ExUnit.start(formatters: [ExUnit.CLIFormatter, Playwright.Test.BlobFormatter])

  The zip is upstream's blob format, version #{@current_blob_report_version}: `report.jsonl`, the reporter API's events of
  the run (`onConfigure`, `onProject` with the suite, then each test's `onTestBegin`, its steps,
  `onAttach`, `onStdIO` and `onTestEnd`, `onError` and `onEnd`), and the attachments' files in
  `resources/`. It goes to `blob-report/report.zip` (`report-N.zip` in partition `N`,
  `MIX_TEST_PARTITION`), after the formatter deletes `blob-report/`. Options are
  `config :playwright, :test, blob_report: [...]`, upstream's `reporter: [['blob', { ... }]]`, each
  overridden by its environment variable:

    * `:output_dir` (`PLAYWRIGHT_BLOB_OUTPUT_DIR`) - `"blob-report"` by default, relative to the
      working directory.
    * `:file_name` (`PLAYWRIGHT_BLOB_OUTPUT_NAME`) - the zip's name in it, ending in `.zip`.
    * `:output_file` (`PLAYWRIGHT_BLOB_OUTPUT_FILE`) - the zip's path, over the other two; the
      folder isn't deleted then.

  The tests and results are those `Playwright.Test.HTMLFormatter` reports, written when the suite
  finishes. Deviations: a test's error is ExUnit's text of the failure (its `message`), with its
  location, not a JS error's `message` and `stack`; a partition's shard is `%{current: N}` without
  its `total` (Mix doesn't tell ExUnit the number of partitions), so the zip's name isn't
  padded; the metadata's `userAgent` names this library. Not ported: `PWTEST_BOT_NAME` (a report
  name), the command hash in the zip's name.

  Port of `#{@upstream}`.
  """

  # `BlobReporter extends TeleReporterEmitter`: `this` is the emitter's state
  # (`Playwright.Test.TeleReporterEmitter`), with `_impl` this module for its
  # `_serialize_attachments/2`, and the blob's fields.

  use GenServer

  alias Playwright.Test.GitHubFormatter
  alias Playwright.Test.Report
  alias Playwright.Test.TeleReporterEmitter
  alias Playwright.Test.TestInfo

  @doc false
  # `currentBlobReportVersion`, which `Playwright.Test.MergeReports` reads.
  def current_blob_report_version, do: @current_blob_report_version

  # class BlobReporter

  # constructor
  @impl true
  def init(opts) do
    config = Playwright.Test.Options.config()
    options = config.blob_report |> Map.new(fn {key, value} -> {camelize(key), value} end)

    if options[:fileName] && !String.ends_with?(options.fileName, ".zip"),
      do: raise("Blob report file name must end with .zip extension: #{options.fileName}")

    this =
      Map.merge(TeleReporterEmitter.new(), %{
        _impl: __MODULE__,
        _attachments: [],
        _options: options,
        _salt: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower),
        _config: nil,
        # Elixir only: the ExUnit side, as `Playwright.Test.HTMLFormatter`'s.
        table: :ets.new(Keyword.get(opts, :blob_formatter_table, __MODULE__), [:named_table, :public, :set]),
        retry: TestInfo.retry(opts[:only_test_ids]),
        deps: Keyword.get_lazy(opts, :blob_formatter_deps, &GitHubFormatter.deps/0),
        tests: [],
        errors: [],
        max_failures: opts[:max_failures],
        # The run's test timeout (ExUnit's, none under `--trace`), the project's, as
        # `Playwright.Test.JSONFormatter`'s.
        timeout: if(opts[:trace], do: :infinity, else: opts[:timeout]),
        start_time: System.os_time(:millisecond),
        run_config: config
      })

    {:ok, this}
  end

  @doc false
  def on_configure(this, config) do
    metadata = %{
      version: @current_blob_report_version,
      # deviation: the library's, for `getUserAgent()`.
      userAgent:
        "playwright_ex/#{Application.spec(:playwright, :vsn)} (Playwright #{Playwright.Driver.version()}; Elixir #{System.version()})",
      # name: process.env.PWTEST_BOT_NAME  -- not ported
      shard: config[:shard],
      # `path.sep`: Elixir's paths use `/` on every OS (`Path.expand/1`'s `c:/...` on Windows), so
      # the blob's do too.
      pathSeparator: "/"
    }

    this = %{this | _messages: [%{method: "onBlobReportMetadata", params: metadata} | this._messages]}
    this = %{this | _config: config}
    TeleReporterEmitter.on_configure(this, config)
  end

  @doc false
  def on_end(this, result) do
    this = TeleReporterEmitter.on_end(this, result)
    zip_file_name = _prepare_output_file(this)

    resources =
      for %{originalPath: original_path, zipEntryPath: zip_entry_path} <- Enum.reverse(this._attachments),
          File.regular?(original_path),
          do: {String.to_charlist(zip_entry_path), File.read!(original_path)}

    lines = Enum.map(TeleReporterEmitter.messages(this), &[stringify(&1), "\n"])

    case :zip.create(String.to_charlist(zip_file_name), resources ++ [{~c"report.jsonl", IO.iodata_to_binary(lines)}]) do
      {:ok, _} -> this
      {:error, reason} -> raise "Failed to write report #{zip_file_name}: " <> inspect(reason)
    end
  end

  @doc false
  def _prepare_output_file(this) do
    # deviation: upstream's destructuring of `undefined` (an empty report name) throws a TypeError.
    {output_file, output_dir} =
      resolve_output_file(this._options, _default_report_name(this, this._config)) ||
        raise("Blob report has no file name: PLAYWRIGHT_BLOB_OUTPUT_NAME or blob_report's file_name is empty")

    # Elixir only: never the working directory, a parent of it, the home directory or `/`.
    if output_dir && !env("PWTEST_BLOB_DO_NOT_REMOVE"), do: Playwright.Test.SafeFs.clear_folder!(output_dir)
    File.mkdir_p!(Path.dirname(output_file))
    output_file
  end

  @doc false
  def _default_report_name(_this, config) do
    report_name = "report"
    # if (this._options._commandHash) ...  -- not ported: no command hash
    # deviation: not padded to the shard's total, which Mix doesn't tell.
    report_name = if shard = config[:shard], do: "#{report_name}-#{shard.current}", else: report_name
    "#{report_name}.zip"
  end

  @doc false
  def _serialize_attachments(this, attachments) do
    {this, attachments} = TeleReporterEmitter._serialize_attachments(this, attachments)

    Enum.map_reduce(attachments, this, fn attachment, this ->
      if !attachment[:path] do
        {attachment, this}
      else
        # Add run guid to avoid clashes between shards.
        sha1 = TestInfo.calculate_sha1(attachment.path <> this._salt)
        # deviation: isomorphic `getExtensionForMimeType` for the `mime` package's `getExtension`.
        extension = Playwright.Isomorphic.MimeType.get_extension_for_mime_type(attachment.contentType)
        new_path = "resources/#{sha1}.#{extension}"
        this = %{this | _attachments: [%{originalPath: attachment.path, zipEntryPath: new_path} | this._attachments]}
        {%{attachment | path: new_path}, this}
      end
    end)
    |> then(fn {attachments, this} -> {this, attachments} end)
  end

  # Elixir only: ExUnit's events, as `Playwright.Test.HTMLFormatter` takes them.

  @impl true
  def handle_cast({:suite_started, _opts}, this), do: {:noreply, %{this | start_time: System.os_time(:millisecond)}}

  def handle_cast({:test_finished, %ExUnit.Test{state: {:excluded, _}}}, this), do: {:noreply, this}

  def handle_cast({:test_finished, %ExUnit.Test{} = test}, this) do
    result = Report.take_result(this.table, test)
    {:noreply, %{this | tests: [Report.test_case(this, test, result, System.os_time(:millisecond)) | this.tests]}}
  end

  def handle_cast({:module_finished, %ExUnit.TestModule{state: {:failed, failures}} = module}, this),
    do: {:noreply, %{this | errors: this.errors ++ [GitHubFormatter.format_error({module, failures})]}}

  def handle_cast({:suite_finished, times_us}, this) do
    config = this.run_config
    suite = %{suites: Report.project_suites(Enum.reverse(this.tests))}
    partition = env("MIX_TEST_PARTITION")

    this =
      on_configure(this, %{
        rootDir: TestInfo.test_dir(),
        version: Playwright.Driver.version(),
        workers: config.workers,
        maxFailures: if(this.max_failures in [nil, :infinity], do: 0, else: this.max_failures),
        metadata: %{},
        shard: if(partition, do: %{current: String.to_integer(partition)})
      })

    project = %{
      outputDir: Path.expand(config.output_dir),
      timeout: Report.timeout(this.timeout),
      testDir: TestInfo.test_dir(),
      snapshotDir: TestInfo.test_dir(),
      use: %{testIdAttribute: config.test_id_attribute}
    }

    suite = %{suite | suites: Enum.map(suite.suites, &%{&1 | project: Map.merge(project, &1.project)})}
    this = TeleReporterEmitter.on_begin(this, suite)
    this = TeleReporterEmitter.replay(this, suite)
    this = Enum.reduce(this.errors, this, &TeleReporterEmitter.on_error(&2, &1))
    # runner/tasks.ts `TestRun`'s status: `failed` with a worker error (a failed `setup_all`, its
    # `onError`) or a failed test.
    status =
      if this.errors != [] or Enum.any?(this.tests, &(&1.outcome == "unexpected")), do: "failed", else: "passed"

    # The run's duration, as ExUnit's "Finished in" (load included).
    duration = (times_us.run + (times_us[:load] || 0)) / 1000
    {:noreply, on_end(this, %{status: status, startTime: this.start_time, duration: duration})}
  end

  def handle_cast(_event, this), do: {:noreply, this}

  # base.ts `resolveOutputFile('BLOB', { ...options, default: { fileName, outputDir: 'blob-report' } })`,
  # relative to the working directory: `{output_file, output_dir}`, `output_dir` `nil` for an
  # output file of its own; `nil` for an empty report name (`if (!reportName) return undefined`).
  @doc false
  def resolve_output_file(options, default_file_name) do
    output_file =
      resolve_from_env("PLAYWRIGHT_BLOB_OUTPUT_FILE") || expand(Report.present(options[:outputFile]))

    if output_file do
      {output_file, nil}
    else
      output_dir =
        resolve_from_env("PLAYWRIGHT_BLOB_OUTPUT_DIR") || expand(Report.present(options[:outputDir])) ||
          Path.expand("blob-report")

      report_name = System.get_env("PLAYWRIGHT_BLOB_OUTPUT_NAME") || options[:fileName] || default_file_name
      if report_name != "", do: {Path.expand(report_name, output_dir), output_dir}
    end
  end

  defp resolve_from_env(name), do: if(value = env(name), do: Path.expand(value))

  # An empty option is unset, as upstream's `if (!outputDir && options.outputDir)`.
  defp expand(nil), do: nil
  defp expand(path), do: Path.expand(path)

  defp env(name) do
    case System.get_env(name) do
      value when value in [nil, ""] -> nil
      value -> value
    end
  end

  defp camelize(key) do
    [first | rest] = key |> Atom.to_string() |> String.split("_")
    String.to_atom(first <> Enum.map_join(rest, &String.capitalize/1))
  end

  # `JSON.stringify(m)`: `nil` is `undefined`, left out.
  defp stringify(data), do: JSON.encode!(json_value(data))

  defp json_value(%{} = map) when not is_struct(map),
    do: for({key, value} <- map, value != nil, into: %{}, do: {key, json_value(value)})

  defp json_value(list) when is_list(list), do: Enum.map(list, &json_value/1)
  # Elixir only: text, as a JS string is (a step's title, an attachment's name), its bytes that
  # aren't UTF-8 replaced (U+FFFD); bodies and stdout that aren't text are base64 already.
  defp json_value(binary) when is_binary(binary), do: String.replace_invalid(binary)
  defp json_value(value), do: value
end
