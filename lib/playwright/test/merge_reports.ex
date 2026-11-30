# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.MergeReports do
  @upstream "packages/playwright/src/reporters/merge.ts"
  @moduledoc """
  Port of `#{@upstream}`: the blob reports (`Playwright.Test.BlobFormatter`) in a folder merged
  into the reports of the given reporters (`"html"`, `Playwright.Test.HTMLFormatter`'s; `"json"`,
  `Playwright.Test.JSONFormatter`'s), as `mix playwright.merge_reports` runs it. Their events go
  through `Playwright.Test.TeleReceiver` to the reporters, each blob's patched first: the test ids
  of a test in two blobs are made unique, the attachments' paths point to the blobs' `resources/`
  (extracted into the folder), the worker indices follow each other.

  Not ported: a merge config file (`-c`, upstream's `rootDirOverride` and `configOverrides`,
  which `PathSeparatorPatcher` serves), so the blobs must come from one test directory; version 1
  blobs (`BlobModernizer`); the string intern pool (`StringInternPool`, a memory saving).
  """

  alias Playwright.Test.BlobFormatter
  alias Playwright.Test.SafeFs
  alias Playwright.Test.MergeReports.AttachmentPathPatcher
  alias Playwright.Test.MergeReports.GlobalErrorPatcher
  alias Playwright.Test.MergeReports.IdsPatcher
  alias Playwright.Test.MergeReports.JsonEventPatchers
  alias Playwright.Test.MergeReports.UniqueFileNameGenerator
  alias Playwright.Test.MergeReports.WorkerIndexPatcher
  alias Playwright.Test.TeleReceiver

  @common_event_names ~w(onBlobReportMetadata onConfigure onProject onBegin onEnd)

  @doc """
  Upstream's `createMergedReport`: merges the blobs in `dir` into the reports of
  `reporter_descriptions` (names: `"html"`, `"json"`). Returns `"passed"`, or `"failed"` when a
  reporter raised. Raises without blobs, or for blobs of different test directories.
  """
  def create_merged_report(dir, reporter_descriptions) do
    # createReporters(config, 'merge', reporterDescriptions), new Multiplexer(reporters)  -- the
    # reporters' `{module, state}`s (`Playwright.Test.TeleReceiver`)
    reporters = Enum.map(reporter_descriptions, &create_reporter/1)
    check_report_folders!(reporters, dir)
    # const stringPool = new StringInternPool();  -- not ported: a memory saving
    # if (!multiplexer.printsToStdio()): a JSON report on stdout gets no status lines.
    print_status =
      if Enum.any?(reporters, fn {module, state} -> module.prints_to_stdio(state) end),
        do: fn _message -> :ok end,
        else: &print_status_to_stdout/1

    print_status.("merging reports from #{dir}")

    shard_files = sorted_shard_files(dir)
    if shard_files == [], do: raise("No report files found in #{dir}")
    event_data = merge_events(dir, shard_files, print_status)

    receiver =
      TeleReceiver.new(reporters, %{
        mergeProjects: false,
        mergeTestCases: false,
        # `pathPackage.normalize(pathPackage.join(rootDir, relativePath))`, `path.win32` for a blob
        # written on Windows (no merge config file, so always the metadata's separator).
        resolvePath: resolve_path(event_data.pathSeparatorFromMetadata)
      })

    print_status.("processing test events")

    dispatch_events = fn receiver, events ->
      Enum.reduce(events, receiver, fn event, receiver ->
        if event["method"] == "onEnd", do: print_status.("building final report")
        receiver = TeleReceiver.dispatch(receiver, event)
        if event["method"] == "onEnd", do: print_status.("finished building report")
        receiver
      end)
    end

    receiver = dispatch_events.(receiver, event_data.prologue)

    {receiver, _used_workers} =
      Enum.reduce(event_data.reports, {receiver, 0}, fn report, {receiver, used_workers} ->
        receiver =
          reporters(
            receiver,
            &apply(&1, :on_report_configure, [
              &2,
              %{reportPath: report.zipFile, config: TeleReceiver.as_full_config(report.config)}
            ])
          )

        events = report.reportFile |> File.read!() |> parse_test_events()
        # new JsonStringInternalizer(stringPool).traverse(events);  -- not ported
        patchers = report.eventPatchers.patchers ++ [{AttachmentPathPatcher, AttachmentPathPatcher.new(dir)}]

        patchers =
          if name = report.metadata["name"],
            do: patchers ++ [{GlobalErrorPatcher, GlobalErrorPatcher.new(name)}],
            else: patchers

        tags = (report.config || %{})["tags"] || []

        patchers =
          if tags != [],
            do: patchers ++ [{GlobalErrorPatcher, GlobalErrorPatcher.new(Enum.join(tags, " "))}],
            else: patchers

        patchers = patchers ++ [{WorkerIndexPatcher, WorkerIndexPatcher.new(used_workers)}]
        {event_patchers, events} = JsonEventPatchers.patch_events(%{report.eventPatchers | patchers: patchers}, events)
        {WorkerIndexPatcher, worker_index_patcher} = List.last(event_patchers.patchers)
        used_workers = used_workers + WorkerIndexPatcher.used_workers(worker_index_patcher)
        receiver = dispatch_events.(receiver, events)

        receiver =
          reporters(
            receiver,
            &apply(&1, :on_report_end, [
              &2,
              %{reportPath: report.zipFile, result: TeleReceiver.as_full_result(report.fullResult)}
            ])
          )

        {receiver, used_workers}
      end)

    receiver = dispatch_events.(receiver, event_data.epilogue)
    # The merged report status is intentionally not surfaced as a failure - the
    # merge command only fails when a reporter itself errors.
    if receiver._hasReporterErrors, do: "failed", else: "passed"
  end

  @doc false
  def parse_common_events(report_jsonl) do
    report_jsonl
    |> split_buffer_lines()
    # quick filter
    |> Enum.filter(&String.contains?(&1, @common_event_names))
    |> Enum.map(&JSON.decode!/1)
    |> Enum.filter(&(&1["method"] in @common_event_names))
  end

  @doc false
  def parse_test_events(report_jsonl) do
    report_jsonl
    |> split_buffer_lines()
    |> Enum.filter(&(&1 != ""))
    |> Enum.map(&JSON.decode!/1)
    |> Enum.reject(&(&1["method"] in @common_event_names))
  end

  # splitBufferLines  -- ported as `String.split/2` on "\n"
  defp split_buffer_lines(buffer), do: String.split(buffer, "\n")

  @doc false
  def extract_and_parse_reports(dir, shard_files, print_status) do
    File.mkdir_p!(Path.join(dir, "resources"))

    {shard_events, _report_names} =
      Enum.flat_map_reduce(shard_files, UniqueFileNameGenerator.new(), fn file, report_names ->
        absolute_path = Path.join(dir, file)
        print_status.("extracting: #{Path.relative_to_cwd(absolute_path)}")
        # The entries' names as the zip has them (`:zip.unzip/2` rewrites an unsafe one), each
        # checked before anything is written (`Playwright.Test.SafeFs.destination!/2`).
        {:ok, listing} = :zip.list_dir(String.to_charlist(absolute_path))
        for {:zip_file, name, _info, _comment, _offset, _size} <- listing, do: SafeFs.destination!(dir, to_string(name))
        {:ok, entries} = :zip.unzip(String.to_charlist(absolute_path), [:memory])

        entries
        |> Enum.map(fn {name, content} -> {to_string(name), content} end)
        |> Enum.sort()
        |> Enum.flat_map_reduce(report_names, fn {entry_name, content}, report_names ->
          # `extractZip`'s "Out of bound path": the entry's folder, its symlinks resolved, in `dir`.
          report_file = SafeFs.destination!(dir, entry_name)

          {report_file, report_names, events} =
            if String.ends_with?(entry_name, ".jsonl") do
              {report_file, report_names} = UniqueFileNameGenerator.make_unique(report_names, report_file)
              parsed_events = parse_common_events(content)
              metadata = find_metadata(parsed_events, file)
              # parsedEvents = modernizer.modernize(metadata.version, parsedEvents);  -- not ported: version 1 blobs
              {report_file, report_names,
               [%{zipFile: absolute_path, reportFile: report_file, metadata: metadata, parsedEvents: parsed_events}]}
            else
              {report_file, report_names, []}
            end

          File.mkdir_p!(Path.dirname(report_file))
          File.write!(report_file, content)
          {events, report_names}
        end)
      end)

    shard_events
  end

  # deviation: OTP's `:zip`, which rewrites an unsafe entry name (`a/../../x` is `x`), where
  # upstream's `ZipFile` (`packages/utils/zipFile.ts`) opens the zip with yauzl, which rejects an
  # entry name that is absolute, has a backslash or a `..` segment (its `validateFileName`,
  # `Playwright.Test.SafeFs.validate_entry_name!/1`): the merge fails with yauzl's error.

  @doc false
  def find_metadata(events, file) do
    case events do
      [%{"method" => "onBlobReportMetadata", "params" => metadata} | _] ->
        if metadata["version"] > BlobFormatter.current_blob_report_version(),
          do: raise("Blob report #{file} was created with a newer version of Playwright.")

        if metadata["version"] < BlobFormatter.current_blob_report_version(),
          do:
            raise(
              "Blob report #{file} was created with an older version of Playwright (version 1), which isn't supported."
            )

        metadata

      _ ->
        raise "No metadata event found in #{file}"
    end
  end

  @doc false
  def merge_events(dir, shard_report_files, print_status) do
    blobs = extract_and_parse_reports(dir, shard_report_files, print_status)

    # Sort by (report name; shard; file name), so that salt generation below is deterministic.
    blobs =
      Enum.sort_by(blobs, &{&1.metadata["name"] || "", get_in(&1.metadata, ["shard", "current"]) || 0, &1.zipFile})

    print_status.("merging events")

    {reports, {configure_events, project_events, end_events, _global_test_id_set}} =
      blobs
      |> Enum.with_index()
      |> Enum.map_reduce({[], [], [], MapSet.new()}, fn {blob, i},
                                                        {configure_events, project_events, end_events, global} ->
        # Generate unique salt for each blob.
        %{parsedEvents: parsed_events, metadata: metadata, reportFile: report_file, zipFile: zip_file} = blob
        event_patchers = %{patchers: [{IdsPatcher, IdsPatcher.new(metadata["name"], to_string(i), global)}]}
        # if (rootDirOverride) ... PathSeparatorPatcher  -- not ported: no merge config file
        {event_patchers, parsed_events} = JsonEventPatchers.patch_events(event_patchers, parsed_events)
        [{IdsPatcher, ids_patcher}] = event_patchers.patchers

        config = Enum.find_value(parsed_events, &(&1["method"] == "onConfigure" && &1["params"]["config"]))
        full_result = Enum.find_value(parsed_events, &(&1["method"] == "onEnd" && &1["params"]["result"]))

        acc = {
          configure_events ++ Enum.filter(parsed_events, &(&1["method"] == "onConfigure")),
          project_events ++ Enum.filter(parsed_events, &(&1["method"] == "onProject")),
          end_events ++ for(event <- parsed_events, event["method"] == "onEnd", do: %{event: event, metadata: metadata}),
          ids_patcher.globalTestIdSet
        }

        # Save information about the reports to stream their test events later.
        {%{
           eventPatchers: event_patchers,
           reportFile: report_file,
           zipFile: zip_file,
           metadata: metadata,
           config: config,
           fullResult: full_result
         }, acc}
      end)

    %{
      prologue: [merge_configure_events(configure_events)] ++ project_events ++ [%{"method" => "onBegin"}],
      reports: reports,
      epilogue: [merge_end_events(end_events), %{"method" => "onExit"}],
      pathSeparatorFromMetadata: List.first(blobs) && List.first(blobs).metadata["pathSeparator"]
    }
  end

  @doc false
  def merge_configure_events(configure_events) do
    if configure_events == [], do: raise("No configure events found")

    config = %{
      "configFile" => nil,
      "globalTimeout" => 0,
      "maxFailures" => 0,
      "metadata" => %{},
      "shard" => nil,
      "rootDir" => "",
      "version" => "",
      "workers" => 0,
      "globalSetup" => nil,
      "globalTeardown" => nil
    }

    config = Enum.reduce(configure_events, config, &merge_configs(&2, &1["params"]["config"]))
    root_dirs = configure_events |> Enum.map(& &1["params"]["config"]["rootDir"]) |> Enum.uniq()

    if length(root_dirs) > 1 do
      raise Enum.join(
              [
                "Blob reports being merged were recorded with different test directories, and",
                "merging cannot proceed. This may happen if you are merging reports from",
                "machines with different environments, like different operating systems or",
                "if the tests ran with different playwright configs.",
                "",
                # deviation: no merge config file (`-c`) to force it.
                "Found directories:"
                | root_dirs
              ],
              "\n"
            )
    end

    %{"method" => "onConfigure", "params" => %{"config" => config}}
  end

  @doc false
  def merge_configs(to, from) do
    to
    |> Map.merge(from)
    |> Map.merge(%{
      "metadata" =>
        (to["metadata"] || %{})
        |> Map.merge(from["metadata"] || %{})
        |> Map.put(
          "actualWorkers",
          ((to["metadata"] || %{})["actualWorkers"] || 0) + ((from["metadata"] || %{})["actualWorkers"] || 0)
        ),
      "shard" => nil,
      "workers" => (to["workers"] || 0) + (from["workers"] || 0)
    })
  end

  @doc false
  def merge_end_events(end_events) do
    start_time = if end_events != [], do: 10_000_000_000_000, else: System.os_time(:millisecond)

    {status, start_time, end_time} =
      Enum.reduce(end_events, {"passed", start_time, 0}, fn %{event: event}, {status, start_time, end_time} ->
        shard_result = event["params"]["result"]

        status =
          cond do
            shard_result["status"] == "failed" -> "failed"
            shard_result["status"] == "timedout" and status != "failed" -> "timedout"
            shard_result["status"] == "interrupted" and status not in ["failed", "timedout"] -> "interrupted"
            true -> status
          end

        {status, min(start_time, shard_result["startTime"]),
         max(end_time, shard_result["startTime"] + shard_result["duration"])}
      end)

    %{
      "method" => "onEnd",
      "params" => %{"result" => %{"status" => status, "startTime" => start_time, "duration" => end_time - start_time}}
    }
  end

  @doc false
  def sorted_shard_files(dir), do: dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".zip")) |> Enum.sort()

  @doc false
  def print_status_to_stdout(message), do: IO.puts(message)

  # class PathSeparatorPatcher  -- not ported: only with a merge config file
  # class BlobModernizer  -- not ported: version 1 blobs

  @doc false
  # Elixir only: the HTML report's folder, which it clears before it writes the report
  # (`Playwright.Test.SafeFs.clear_folder!/1`), neither holds `dir` (the blobs) nor is in
  # `dir/resources` (the attachments extracted from them, which the report copies): they would be
  # gone. Real paths compared (`SafeFs.inside?/2`).
  def check_report_folders!(reporters, dir) do
    resources = Path.join(dir, "resources")

    for {Playwright.Test.HTMLFormatter, state} <- reporters,
        folder = Playwright.Test.HTMLFormatter._resolve_options(state).outputFolder do
      if SafeFs.inside?(folder, dir),
        do:
          raise(
            ArgumentError,
            "the HTML report's folder #{folder} holds the blobs to merge (#{dir}), which it would clear"
          )

      if SafeFs.inside?(resources, folder),
        do:
          raise(
            ArgumentError,
            "the HTML report's folder #{folder} is in the merge's resources (#{resources}), which it would clear"
          )
    end

    :ok
  end

  # Elixir only: a reporter of `create_merged_report/2`'s, by its name (`createReporters`).
  defp create_reporter("html"), do: {Playwright.Test.HTMLFormatter, Playwright.Test.HTMLFormatter.new_reporter("merge")}

  defp create_reporter("json"),
    do: {Playwright.Test.MergeReports.JSONReporter, Playwright.Test.MergeReports.JSONReporter.new()}

  defp create_reporter(name), do: raise(ArgumentError, ~s(unknown reporter "#{name}", expected "html" or "json"))

  # The receiver's reporters' calls (`multiplexer.onReportConfigure`, `onReportEnd`).
  defp reporters(receiver, call), do: TeleReceiver.reporters(receiver, call)

  @doc false
  # `const pathSeparator = eventData.pathSeparatorFromMetadata ?? path.sep;` and its `pathPackage`'s
  # `normalize(join(rootDir, relativePath))`.
  def resolve_path("\\"), do: &win32_normalize(&1 <> "\\" <> &2)
  def resolve_path(_posix), do: &normalize(Path.join(&1, &2))

  # `path.win32.normalize`: `/` as `\\`, `.` and `..` segments resolved, the device (`C:`,
  # `\\\\server\\share`) and root kept.
  defp win32_normalize(path) do
    path = String.replace(path, "/", "\\")

    {device, absolute?, rest} =
      case Regex.run(~r/\A(\\\\[^\\]+\\[^\\]+|[A-Za-z]:)?(\\)?(.*)\z/s, path) do
        [_, "\\\\" <> _ = unc, _sep, rest] -> {unc, true, rest}
        [_, device, sep, rest] -> {device, sep == "\\", rest}
      end

    segments =
      rest
      |> String.split("\\")
      |> Enum.reduce([], fn
        "", acc -> acc
        ".", acc -> acc
        "..", [last | acc] when last != ".." -> acc
        "..", [] when absolute? -> []
        segment, acc -> [segment | acc]
      end)

    device <> if(absolute?, do: "\\", else: "") <> (segments |> Enum.reverse() |> Enum.join("\\"))
  end

  # `path.posix.normalize`: `.` and `..` segments resolved.
  defp normalize(path) do
    {absolute?, segments} =
      case String.split(path, "/") do
        ["" | rest] -> {true, rest}
        segments -> {false, segments}
      end

    segments =
      Enum.reduce(segments, [], fn
        "", acc -> acc
        ".", acc -> acc
        "..", [last | acc] when last != ".." -> acc
        segment, acc -> [segment | acc]
      end)

    if(absolute?, do: "/", else: "") <> (segments |> Enum.reverse() |> Enum.join("/"))
  end
end

defmodule Playwright.Test.MergeReports.UniqueFileNameGenerator do
  @moduledoc false
  # `UniqueFileNameGenerator`: `this` is its used names.

  @doc false
  def new, do: MapSet.new()

  @doc false
  # `{name, this}`.
  def make_unique(this, name) do
    if !MapSet.member?(this, name) do
      {name, MapSet.put(this, name)}
    else
      extension = Path.extname(name)
      name = String.slice(name, 0, String.length(name) - String.length(extension))

      Enum.reduce_while(Stream.iterate(1, &(&1 + 1)), this, fn index, this ->
        candidate = "#{name}-#{index}#{extension}"
        if MapSet.member?(this, candidate), do: {:cont, this}, else: {:halt, {candidate, MapSet.put(this, candidate)}}
      end)
    end
  end
end

defmodule Playwright.Test.MergeReports.IdsPatcher do
  @moduledoc false
  # `IdsPatcher`: `this` holds its maps; `patch_event/2` returns `{this, event}`.

  # constructor
  @doc false
  def new(bot_name, salt, global_test_id_set),
    do: %{_botName: bot_name, _salt: salt, _testIdsMap: %{}, globalTestIdSet: global_test_id_set}

  @doc false
  def patch_event(this, %{"method" => method, "params" => params} = event) do
    case method do
      "onProject" ->
        {this, project} = _on_project(this, params["project"])
        {this, put_in(event, ["params", "project"], project)}

      method when method in ["onAttach", "onTestBegin", "onStepBegin", "onStepEnd", "onStdIO"] ->
        if params["testId"] do
          {this, test_id} = _map_test_id(this, params["testId"])
          {this, put_in(event, ["params", "testId"], test_id)}
        else
          {this, event}
        end

      "onTestEnd" ->
        {this, test_id} = _map_test_id(this, params["test"]["testId"])
        {this, put_in(event, ["params", "test", "testId"], test_id)}

      _ ->
        {this, event}
    end
  end

  def patch_event(this, event), do: {this, event}

  @doc false
  def _on_project(this, project) do
    project = Map.put_new(project, "metadata", %{})
    {suites, this} = Enum.map_reduce(project["suites"], this, fn suite, this -> swap(_update_test_ids(this, suite)) end)
    {this, %{project | "suites" => suites}}
  end

  @doc false
  def _update_test_ids(this, suite) do
    {entries, this} =
      Enum.map_reduce(suite["entries"], this, fn entry, this ->
        if Map.has_key?(entry, "testId"),
          do: swap(_update_test_id(this, entry)),
          else: swap(_update_test_ids(this, entry))
      end)

    {this, %{suite | "entries" => entries}}
  end

  @doc false
  def _update_test_id(this, test) do
    {this, test_id} = _map_test_id(this, test["testId"])
    test = %{test | "testId" => test_id}
    test = if this._botName, do: Map.put(test, "tags", ["@" <> this._botName | test["tags"] || []]), else: test
    {this, test}
  end

  @doc false
  def _map_test_id(this, test_id) do
    cond do
      # already mapped
      Map.has_key?(this._testIdsMap, test_id) ->
        {this, this._testIdsMap[test_id]}

      # test id is used in another blob, so we need to salt it.
      MapSet.member?(this.globalTestIdSet, test_id) ->
        t2 = test_id <> this._salt

        {%{
           this
           | globalTestIdSet: MapSet.put(this.globalTestIdSet, t2),
             _testIdsMap: Map.put(this._testIdsMap, test_id, t2)
         }, t2}

      true ->
        {%{
           this
           | globalTestIdSet: MapSet.put(this.globalTestIdSet, test_id),
             _testIdsMap: Map.put(this._testIdsMap, test_id, test_id)
         }, test_id}
    end
  end

  defp swap({this, value}), do: {value, this}
end

defmodule Playwright.Test.MergeReports.AttachmentPathPatcher do
  @moduledoc false
  # `AttachmentPathPatcher`: `this` is the resource dir.

  # constructor
  @doc false
  def new(resource_dir), do: %{_resourceDir: resource_dir}

  @doc false
  def patch_event(this, %{"method" => "onAttach"} = event),
    do: {this, update_in(event, ["params", "attachments"], &_patch_attachments(this, &1))}

  def patch_event(this, %{"method" => "onTestEnd"} = event),
    do:
      {this,
       update_in(
         event,
         ["params", "result"],
         &Map.update(&1, "attachments", nil, fn a -> a && _patch_attachments(this, a) end)
       )}

  def patch_event(this, event), do: {this, event}

  @doc false
  def _patch_attachments(this, attachments) do
    resource_root = Path.expand(this._resourceDir)

    for attachment <- attachments do
      case attachment["path"] do
        nil ->
          attachment

        path ->
          joined = Path.expand(path, resource_root)
          # isPathInside
          if String.starts_with?(joined, resource_root <> "/"),
            do: %{attachment | "path" => joined},
            else: %{attachment | "path" => nil}
      end
    end
  end
end

defmodule Playwright.Test.MergeReports.GlobalErrorPatcher do
  @moduledoc false
  # `GlobalErrorPatcher`.

  # constructor
  @doc false
  def new(bot_name), do: %{_prefix: "(#{bot_name}) "}

  @doc false
  def patch_event(this, %{"method" => "onError"} = event) do
    error = event["params"]["error"]
    error = if error["message"], do: %{error | "message" => this._prefix <> error["message"]}, else: error
    error = if error["stack"], do: %{error | "stack" => this._prefix <> error["stack"]}, else: error
    {this, put_in(event, ["params", "error"], error)}
  end

  def patch_event(this, event), do: {this, event}
end

defmodule Playwright.Test.MergeReports.WorkerIndexPatcher do
  @moduledoc false
  # `WorkerIndexPatcher`.

  # Elixir only: a `Playwright.Test.BlobFormatter` blob's results have `workerIndex` -1 (ExUnit
  # has no workers), which upstream's `onTestBegin` never has: left as it is, and a blob of them
  # alone uses no workers (`_workers`: whether a result had one).

  # constructor
  @doc false
  def new(base_worker_index), do: %{_baseWorkerIndex: base_worker_index, _maxWorkerIndex: 0, _workers: nil}

  @doc false
  def patch_event(this, %{"method" => "onTestBegin"} = event) do
    case event["params"]["result"]["workerIndex"] do
      worker_index when worker_index < 0 ->
        {%{this | _workers: this._workers || false}, event}

      worker_index ->
        this = %{this | _maxWorkerIndex: max(this._maxWorkerIndex, worker_index), _workers: true}
        {this, put_in(event, ["params", "result", "workerIndex"], worker_index + this._baseWorkerIndex)}
    end
  end

  def patch_event(this, event), do: {this, event}

  @doc false
  def used_workers(%{_workers: false}), do: 0
  def used_workers(this), do: this._maxWorkerIndex + 1
end

defmodule Playwright.Test.MergeReports.JsonEventPatchers do
  @moduledoc false
  # `JsonEventPatchers`: `this.patchers` are `{module, state}`s.

  @doc false
  # `{this, events}`, each event through each patcher.
  def patch_events(this, events) do
    {events, patchers} =
      Enum.map_reduce(events, this.patchers, fn event, patchers ->
        {patchers, event} =
          Enum.map_reduce(patchers, event, fn {module, state}, event ->
            {state, event} = module.patch_event(state, event)
            {{module, state}, event}
          end)

        {event, patchers}
      end)

    {%{this | patchers: patchers}, events}
  end
end

defmodule Playwright.Test.MergeReports.JSONReporter do
  @moduledoc false
  # Elixir only: `Playwright.Test.JSONFormatter`'s report of the reporter API's suite
  # (`Playwright.Test.TeleReceiver`'s), as upstream's `JSONReporter` writes it from the suite
  # (`_serializeSuite`, `_serializeTest`, `_serializeTestResult`, `_serializeTestStep` of
  # `packages/playwright/src/reporters/json.ts`), where the formatter builds its entries from
  # ExUnit's tests. Deviation: a result's `error` is its first `TestError`, ExUnit's text of the
  # failure, without a `stack` (the blob has none), so no `errorLocation`.

  alias Playwright.Test.JSONFormatter

  def new, do: %{json: JSONFormatter.new_reporter(), config: nil, suite: nil, errors: []}

  # `JSONReporter.printsToStdio`: without an output file.
  def prints_to_stdio(this), do: this.json.resolved_output_file == nil
  def on_configure(this, config), do: %{this | config: config}
  def on_begin(this, suite), do: %{this | suite: suite}
  def on_error(this, error), do: %{this | errors: this.errors ++ [drop_nil(error)]}
  def on_report_configure(this, _params), do: this
  def on_report_end(this, _params), do: this
  def on_exit(this), do: this

  def on_end(this, result) do
    root_dir = this.config.rootDir

    entries =
      for {project_suite, index} <- Enum.with_index(this.suite.suites),
          file_suite <- project_suite.suites,
          {test, describe} <- tests(file_suite.entries, nil) do
        name = project_suite.project.name
        file = Path.relative_to(test.location.file, root_dir, force: true)

        %{
          file: file,
          describe: describe,
          title: test.title,
          line: test.location.line,
          ok: test.outcome != "unexpected",
          id: test.id,
          project_order: {index, name},
          test: %{
            timeout: test.timeout,
            annotations: Enum.map(test.annotations, &drop_nil(Map.take(&1, [:type, :description]))),
            expectedStatus: test.expectedStatus,
            projectId: name,
            projectName: name,
            results: Enum.map(test.results, &result/1),
            status: test.outcome
          }
        }
      end

    # The merged config, with the projects the suite has (`onProject`'s, after `onConfigure`).
    run = Map.put(this.config, :projects, Enum.map(this.suite.suites, & &1.project))
    JSONFormatter.write_report(this.json, entries, this.errors, result.startTime, result.duration, run)
    this
  end

  # Each test of `entries` with its describe (`{title, line}`, the outermost), in order.
  defp tests(entries, describe) do
    Enum.flat_map(entries, fn
      %{type: :test} = test -> [{test, describe}]
      suite -> tests(suite.entries, describe || {suite.title, (suite.location && suite.location.line) || 0})
    end)
  end

  defp result(result) do
    errors = for error <- result.errors, do: %{message: error.message, location: error[:location]}

    %{
      status: result.status,
      duration: result.duration,
      error: List.first(errors),
      errors: errors,
      stdout: Enum.map(result.stdout, &JSONFormatter.stdio_entry/1),
      stderr: Enum.map(result.stderr, &JSONFormatter.stdio_entry/1),
      retry: result.retry,
      steps: steps(result.steps),
      startTime: result.startTime |> round() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601(),
      annotations: Enum.map(result.annotations, &drop_nil(Map.take(&1, [:type, :description]))),
      attachments:
        for a <- result.attachments do
          %{name: a.name, contentType: a.contentType, path: a[:path], body: a[:body] && Base.encode64(a.body)}
        end
    }
  end

  defp steps(steps) do
    case for(step <- steps, step.category == "test.step", do: step) do
      [] ->
        nil

      steps ->
        for step <- steps,
            do: %{
              title: step.title,
              subtitle: step[:subtitle],
              duration: step.duration,
              error: step.error && drop_nil(step.error),
              steps: steps(step.steps)
            }
    end
  end

  defp drop_nil(map), do: for({key, value} <- map, value != nil, into: %{}, do: {key, value})
end
