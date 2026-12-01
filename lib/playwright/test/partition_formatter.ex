defmodule Playwright.Test.PartitionFormatter do
  @moduledoc """
  An ExUnit formatter that writes one partition's results of `mix test --partitions`, with the
  files they attach, to `partition-report/report-N.zip` (`N` its `MIX_TEST_PARTITION`), for
  `mix playwright.merge_reports` to merge into one HTML or JSON report. Elixir only, not
  Playwright Test's `blob` format:

      MIX_TEST_PARTITION=2 mix test --partitions 4 --formatter ExUnit.CLIFormatter --formatter Playwright.Test.PartitionFormatter

  The folder is `config :playwright, :test, partition_report_dir: "partition-report"`. See
  [Partitioned runs](test-artifacts.md#partitioned-runs).
  """

  # The zip holds `report.bin`, the run's data (`:erlang.term_to_binary/1`: the formatters' maps
  # as they are, atoms and tuples included, so nothing is re-derived on read), and the attachment
  # files under `attachments/`, their paths in the data relative to the zip.

  use GenServer

  alias Playwright.Test.{GitHubFormatter, HTMLFormatter, JSONFormatter, Report, TestInfo}

  @version 1

  @impl true
  def init(opts) do
    {:ok,
     %{
       table: :ets.new(__MODULE__, [:named_table, :public, :set]),
       # What `Report.test_case/4` and `JSONFormatter.serialize_test_entry/4` read.
       retry: TestInfo.retry(opts[:only_test_ids]),
       deps: GitHubFormatter.deps(),
       # The run's ExUnit options the JSON report's config has.
       opts: Keyword.take(opts, [:max_failures, :timeout, :trace]),
       tests: [],
       errors: [],
       start_time: System.os_time(:millisecond)
     }}
  end

  @impl true
  def handle_cast({:suite_started, _opts}, this), do: {:noreply, %{this | start_time: System.os_time(:millisecond)}}
  def handle_cast({:test_finished, %ExUnit.Test{state: {:excluded, _}}}, this), do: {:noreply, this}

  def handle_cast({:test_finished, %ExUnit.Test{} = test}, this) do
    result = Report.take_result(this.table, test)
    now = System.os_time(:millisecond)
    entry = {Report.test_case(this, test, result, now), JSONFormatter.serialize_test_entry(this, test, result, now)}
    {:noreply, %{this | tests: [entry | this.tests]}}
  end

  def handle_cast({:module_finished, %ExUnit.TestModule{state: {:failed, failures}} = module}, this),
    do: {:noreply, %{this | errors: this.errors ++ [GitHubFormatter.format_error({module, failures})]}}

  def handle_cast({:suite_finished, times_us}, this) do
    write!(this, (times_us.run + (times_us[:load] || 0)) / 1000)
    {:noreply, this}
  end

  def handle_cast(_event, this), do: {:noreply, this}

  defp write!(this, duration) do
    {test_cases, json_entries} = this.tests |> Enum.reverse() |> Enum.unzip()

    paths =
      for test_case <- test_cases,
          result <- test_case.results,
          %{path: path} <- result.attachments,
          is_binary(path) and File.regular?(path),
          uniq: true,
          do: path

    names = paths |> Enum.with_index(&{&1, "attachments/#{&2}/#{Path.basename(&1)}"}) |> Map.new()

    data = %{
      version: @version,
      test_cases: test_cases,
      json_entries: json_entries,
      errors: this.errors,
      opts: this.opts,
      start_time: this.start_time,
      duration: duration,
      attachments: Map.values(names)
    }

    folder = Path.expand(Playwright.Test.Options.config().partition_report_dir)
    File.mkdir_p!(folder)

    partition = System.get_env("MIX_TEST_PARTITION", "")
    file = if partition == "", do: "report.zip", else: "report-#{partition}.zip"
    # `mix test` passes `--partitions` to ExUnit only as its files: it's in the command line,
    # unless an alias adds it (then only the duplicate-test check applies).
    {argv, _args, _invalid} = OptionParser.parse(System.argv(), switches: [partitions: :integer])
    data = Map.merge(data, %{partition: partition, partitions: argv[:partitions]})

    # Every entry staged as a file under its name, `:zip` reading each from disk (an entry from
    # memory before them leaves them empty): an attachment hard-linked, else copied.
    staging = Path.join(folder, ".#{file}")
    File.rm_rf!(staging)

    try do
      for {path, name} <- names, dest = Path.join(staging, name) do
        File.mkdir_p!(Path.dirname(dest))
        with {:error, _} <- File.ln(path, dest), do: File.cp!(path, dest)
      end

      File.mkdir_p!(staging)
      File.write!(Path.join(staging, "report.bin"), :erlang.term_to_binary(rewrite_paths(data, names)))
      entries = for name <- ["report.bin" | Map.values(names)], do: String.to_charlist(name)
      {:ok, _} = :zip.create(String.to_charlist(Path.join(folder, file)), entries, cwd: String.to_charlist(staging))
    after
      File.rm_rf!(staging)
    end
  end

  @doc false
  # `mix playwright.merge_reports`: the zips in `dir` merged, handed to each reporter's formatter
  # (`"html"`, `"json"`) as its state at the end of a run, the run from the earliest start to the
  # latest end.
  def merge!(dir, reporters) do
    partitions = read!(dir)
    check_one_run!(partitions)
    check_unique_ids!(partitions)
    start_time = partitions |> Enum.map(& &1.start_time) |> Enum.min()
    end_time = partitions |> Enum.map(&(&1.start_time + &1.duration)) |> Enum.max()
    times_us = %{run: round((end_time - start_time) * 1000), load: nil}
    errors = Enum.flat_map(partitions, & &1.errors)
    opts = hd(partitions).opts

    for reporter <- reporters do
      {formatter, tests, errors_key} =
        case reporter do
          "html" -> {HTMLFormatter, Enum.flat_map(partitions, & &1.test_cases), :_topLevelErrors}
          "json" -> {JSONFormatter, Enum.flat_map(partitions, & &1.json_entries), :errors}
        end

      {:ok, this} = formatter.init(opts)
      if reporter == "html", do: check_html_folder!(HTMLFormatter._resolve_options(this).outputFolder, dir)
      this = %{this | tests: Enum.reverse(tests), start_time: start_time} |> Map.replace!(errors_key, errors)
      formatter.handle_cast({:suite_finished, times_us}, this)
    end

    :ok
  end

  @doc false
  # The HTML formatter removes its output folder first: the reports to merge must not be in it.
  def check_html_folder!(output_folder, dir) do
    if Path.expand(output_folder) == Path.expand(dir) or HTMLFormatter._is_subdirectory(output_folder, dir) do
      raise "The HTML report's output folder #{output_folder} holds the partition reports of #{dir} and is " <>
              "removed before the report is written: keep the partition reports in a folder of their own"
    end
  end

  defp read!(dir) do
    zips = Path.wildcard(Path.join(Path.expand(dir), "*.zip"))
    if zips == [], do: raise("No partition reports (*.zip) in #{dir}")
    # The atoms of the data are the library's (`:safe` creates none).
    Code.ensure_all_loaded(Application.spec(:playwright, :modules))

    for zip <- zips do
      folder = Path.rootname(zip)
      # OTP keeps every entry, `..` and absolute ones too, inside `cwd`.
      {:ok, _files} = :zip.unzip(String.to_charlist(zip), cwd: String.to_charlist(folder))

      case folder |> Path.join("report.bin") |> File.read!() |> :erlang.binary_to_term([:safe]) do
        %{version: @version} = data ->
          data = rewrite_paths(data, Map.new(data.attachments, &{&1, Path.join(folder, &1)}))
          Map.put(data, :zip, Path.basename(zip))

        data ->
          raise "#{zip} is a partition report of format version #{inspect(data[:version])}, " <>
                  "this version of Playwright reads version #{@version}: write it and merge with the same version"
      end
    end
  end

  # One run's partitions, each at most once, when `--partitions` was in the command line.
  defp check_one_run!(partitions) do
    case Enum.uniq_by(partitions, & &1.partitions) do
      [%{partitions: total}] when is_integer(total) ->
        case Enum.find(Enum.group_by(partitions, & &1.partition), &match?({_, [_, _ | _]}, &1)) do
          {partition, [a, b | _]} -> different_runs!(a, b, "both partition #{partition}")
          nil -> :ok
        end

        missing = Enum.map(1..total, &to_string/1) -- Enum.map(partitions, & &1.partition)

        if missing != [],
          do:
            IO.puts(
              :stderr,
              "No report of partition #{Enum.join(missing, ", ")} of #{total}: merged without it. " <>
                "A partition with no test files writes none."
            )

      [_one] ->
        :ok

      [a, b | _] ->
        different_runs!(a, b, "of #{inspect(a.partitions)} and #{inspect(b.partitions)} partitions")
    end
  end

  # The same test never runs in two partitions.
  defp check_unique_ids!(partitions) do
    Enum.reduce(partitions, %{}, fn partition, seen ->
      case Enum.find(partition.test_cases, &Map.has_key?(seen, &1.id)) do
        nil -> Map.merge(seen, Map.new(partition.test_cases, &{&1.id, partition}))
        test -> different_runs!(seen[test.id], partition, ~s(both ran #{test.file}: "#{test.title}"))
      end
    end)
  end

  defp different_runs!(a, b, why) do
    raise "#{a.zip} and #{b.zip} are reports of different runs (#{why}): " <>
            "delete the folder's old reports and merge those of one run"
  end

  # Each attachment's `path` (in a result, a step), by `paths`.
  defp rewrite_paths(%{} = map, paths) when not is_struct(map) do
    Map.new(map, fn
      {:path, path} when is_map_key(paths, path) -> {:path, paths[path]}
      {key, value} -> {key, rewrite_paths(value, paths)}
    end)
  end

  defp rewrite_paths(list, paths) when is_list(list), do: Enum.map(list, &rewrite_paths(&1, paths))
  defp rewrite_paths(value, _paths), do: value
end
