# Copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Test.HTMLFormatter do
  @upstream "packages/playwright/src/reporters/html.ts"
  @moduledoc """
  Playwright Test's `html` reporter as an ExUnit formatter: a self-contained HTML report of the
  run, written to `playwright-report/` when the suite finishes, with the report app the driver
  ships (the one `npx playwright show-report` serves). It prints nothing else, so it runs next to
  `ExUnit.CLIFormatter`:

      mix test --formatter ExUnit.CLIFormatter --formatter Playwright.Test.HTMLFormatter

  Or in `test/test_helper.exs`:

      ExUnit.start(formatters: [ExUnit.CLIFormatter, Playwright.Test.HTMLFormatter])

  Open it with `mix playwright.show_report` (its trace links need it served over HTTP).

  The report lists each test file's tests, with each test's status, duration, errors (ExUnit's
  text of each failure, with the source around it), steps (`Playwright.Test.step/2,3`, the
  driver calls and the matchers, the snippet of the line of each), annotations
  (`Playwright.Test.annotate/1`, `Playwright.Test.fail/2`), stdout and attachments: those of
  `Playwright.Test.attach/2` and the artifacts (`trace`, `screenshot`, `video`, `error-context`),
  copied to `data/` under their SHA-1, and with a trace, the trace viewer in `trace/`, which opens
  it from the test's page. A `describe` is the test's path, a project of `parameterize:`
  (`Playwright.Test.parameters/1`) its project. A failed `setup_all` is an error of the run, and
  its tests have no results.

  The options are `config :playwright, :test, html_report: [...]`, upstream's `reporter: [['html',
  { ... }]]`, each overridden by its environment variable:

    * `:output_folder` (`PLAYWRIGHT_HTML_OUTPUT_DIR`) - `"playwright-report"` by default, relative
      to the working directory. The formatter deletes it first: keep it apart from `output_dir`.
    * `:open` (`PLAYWRIGHT_HTML_OPEN`) - `"always"`, `"never"` or `"on-failure"` (default): serve
      the report and open it in the browser after the run, as `mix playwright.show_report` does,
      which keeps `mix test` running until you press Ctrl+C. Never on CI (`CI` set), when the
      standard output isn't a terminal, or under a coding agent (`CLAUDECODE`, `COPILOT_CLI`), as
      upstream's.
    * `:host`, `:port` (`PLAYWRIGHT_HTML_HOST`, `PLAYWRIGHT_HTML_PORT`) - where `:open` serves it.
    * `:title` (`PLAYWRIGHT_HTML_TITLE`) - the report's title.
    * `:attachments_base_url` (`PLAYWRIGHT_HTML_ATTACHMENTS_BASE_URL`) - `"data/"` by default: the
      URL of the attachments, for a report whose `data/` is hosted elsewhere.
    * `:no_snippets`, `:no_copy_prompt`, `:do_not_inline_assets`, `:merge_files`
      (`PLAYWRIGHT_HTML_NO_SNIPPETS`, ...: `"false"` or `"0"` is `false`, another value `true`) -
      no source snippets for the steps, no button that copies a failure's prompt, the report app
      in `report.js` and `report.css` next to `index.html` instead of inlined, and the report
      app's option to merge the files.

  Deviations: a test has the result of this run only, so a test that passes under `mix test
  --failed` (`Playwright.Test.info/0`'s `retry` 1) shows one result, `flaky`, as in
  `Playwright.Test.JSONFormatter`; the results have no worker (`-1`: ExUnit runs modules, not
  workers); an error's source frame and a step's snippet have no caret (ExUnit's locations have
  no column) and no syntax highlighting (upstream highlights JS); the tests have no tags
  (ExUnit's tags aren't Playwright's), and stderr is never captured (see "Output" in
  `Playwright.Test`). Not ported: `testFilter` options (`mix test`'s filters choose the tests).

  Ported from `#{@upstream}`.
  """

  # Upstream's `HtmlReporter` and its file's functions, and `HtmlBuilder`
  # (`Playwright.Test.HTMLFormatter.HtmlBuilder`). `this` is the GenServer's state. The run's
  # suite is the reporter API's (`Playwright.Test.Report.project_suites/1`), built from ExUnit's
  # tests and `Playwright.Test`'s results (`Playwright.Test.Report.put_result/6`) when the suite
  # finishes, as ExUnit reports a test once. The report's JSON follows
  # `packages/html-reporter/src/types.d.ts`.

  use GenServer

  alias Playwright.Isomorphic.StringUtils
  alias Playwright.Test.GitHubFormatter
  alias Playwright.Test.HTMLFormatter.HtmlBuilder
  alias Playwright.Test.Report
  alias Playwright.Test.TestInfo

  import Playwright.Test.Report, only: [present: 1]

  @html_report_options ["always", "never", "on-failure"]

  # class HtmlReporter

  # constructor
  @impl true
  def init(opts) do
    # Test only, undocumented: another table, for a formatter a test starts while the run's has
    # the default one (which `Playwright.Test.Report.put_result/6` uses).
    table = :ets.new(Keyword.get(opts, :html_formatter_table, __MODULE__), [:named_table, :public, :set])
    config = Playwright.Test.Options.config()

    this = %{
      _options: config.html_report |> Map.new(fn {key, value} -> {camelize(key), value} end) |> Map.put(:_mode, "test"),
      config: nil,
      suite: nil,
      _outputFolder: nil,
      _attachmentsBaseURL: nil,
      _open: nil,
      _port: nil,
      _host: nil,
      _buildResult: nil,
      _topLevelErrors: [],
      _reportConfigs: %{},
      _machines: [],
      # Elixir only: the ExUnit side, as `Playwright.Test.JSONFormatter`'s.
      table: table,
      retry: TestInfo.retry(opts[:only_test_ids]),
      deps: Keyword.get_lazy(opts, :html_formatter_deps, &GitHubFormatter.deps/0),
      tests: [],
      start_time: System.os_time(:millisecond)
    }

    {:ok,
     on_configure(this, %{
       rootDir: TestInfo.test_dir(),
       metadata: %{},
       projects: [%{outputDir: Path.expand(config.output_dir)}]
     })}
  end

  @doc false
  # Elixir only: the reporter of `mode` (`"merge"`) without the formatter's ExUnit side, for
  # `Playwright.Test.MergeReports`.
  def new_reporter(mode) do
    {:ok, this} = init(html_formatter_table: :"#{__MODULE__}.#{System.unique_integer([:positive])}")
    :ets.delete(this.table)
    put_in(this._options[:_mode], mode)
  end

  @doc false
  def version(_this), do: "v2"

  @doc false
  def prints_to_stdio(_this), do: false

  @doc false
  def on_configure(this, config), do: %{this | config: config}

  @doc false
  def on_begin(this, suite) do
    %{outputFolder: output_folder, open: open, attachmentsBaseURL: attachments_base_url, host: host, port: port} =
      _resolve_options(this)

    clashing =
      for project <- this.config.projects,
          _is_subdirectory(output_folder, project.outputDir) or _is_subdirectory(project.outputDir, output_folder),
          uniq: true,
          do: project.outputDir

    for output_dir <- clashing do
      write_line(
        IO.ANSI.red() <>
          "Configuration Error: HTML reporter output folder clashes with the tests output folder:" <> IO.ANSI.reset()
      )

      write_line("""

          html reporter folder: #{IO.ANSI.bright()}#{output_folder}#{IO.ANSI.reset()}
          test results folder: #{IO.ANSI.bright()}#{output_dir}#{IO.ANSI.reset()}\
      """)

      write_line("")

      write_line("""
      HTML reporter will clear its output directory prior to being generated, which will lead to the artifact loss.
      """)
    end

    %{
      this
      | _outputFolder: output_folder,
        _open: open,
        _host: host,
        _port: port,
        _attachmentsBaseURL: attachments_base_url,
        suite: suite
    }
  end

  @doc false
  # `resolveReporterOutputPath('playwright-report', configDir, outputFolder)`: relative to the
  # working directory (upstream's config dir, else its `package.json`'s). An empty string is
  # unset, as JS's `||` has it (`Report.present/1`).
  def _resolve_options(this) do
    options = this._options

    %{
      outputFolder: report_folder_from_env() || Path.expand(present(options[:outputFolder]) || "playwright-report"),
      open: get_html_report_option_process_env() || present(options[:open]) || "on-failure",
      attachmentsBaseURL:
        env("PLAYWRIGHT_HTML_ATTACHMENTS_BASE_URL") || present(options[:attachmentsBaseURL]) || "data/",
      host: env("PLAYWRIGHT_HTML_HOST") || present(options[:host]),
      port: if(port = env("PLAYWRIGHT_HTML_PORT"), do: String.to_integer(port), else: options[:port])
    }
  end

  @doc false
  def _is_subdirectory(parent_dir, dir) do
    relative_path = Path.relative_to(Path.expand(dir), Path.expand(parent_dir), force: true)
    relative_path != "." and not String.starts_with?(relative_path, "..") and Path.type(relative_path) != :absolute
  end

  @doc false
  def on_error(this, error), do: %{this | _topLevelErrors: this._topLevelErrors ++ [error]}

  @doc false
  def on_report_configure(this, params),
    do: %{this | _reportConfigs: Map.put(this._reportConfigs, params.reportPath, params.config)}

  @doc false
  def on_report_end(this, params) do
    case this._reportConfigs[params.reportPath] do
      nil ->
        this

      config ->
        %{this | _machines: this._machines ++ [%{config: config, result: params.result, reportPath: params.reportPath}]}
    end
  end

  @doc false
  def on_end(this, result) do
    project_suites = this.suite.suites
    # Elixir only: never the working directory, a parent of it, the home directory or `/`.
    Playwright.Test.SafeFs.clear_folder!(this._outputFolder)
    no_snippets = parse_boolean_env_var("PLAYWRIGHT_HTML_NO_SNIPPETS") |> default(this._options[:noSnippets])
    no_copy_prompt = parse_boolean_env_var("PLAYWRIGHT_HTML_NO_COPY_PROMPT") |> default(this._options[:noCopyPrompt])

    do_not_inline_assets =
      parse_boolean_env_var("PLAYWRIGHT_HTML_DO_NOT_INLINE_ASSETS")
      |> default(this._options[:doNotInlineAssets])
      |> default(false)

    merge_files = parse_boolean_env_var("PLAYWRIGHT_HTML_MERGE_FILES") |> default(this._options[:mergeFiles])

    builder =
      HtmlBuilder.new(this.config, this._outputFolder, this._attachmentsBaseURL, do_not_inline_assets, %{
        title: env("PLAYWRIGHT_HTML_TITLE") || this._options[:title],
        noSnippets: no_snippets,
        noCopyPrompt: no_copy_prompt,
        mergeFiles: merge_files
      })

    # createTestFilter(this._options, 'HTML')  -- not ported: `mix test`'s filters choose the tests
    build_result =
      HtmlBuilder.build(builder, this.config.metadata, project_suites, result, this._topLevelErrors, this._machines)

    %{this | _buildResult: build_result}
  end

  defp default(nil, value), do: value
  defp default(value, _default), do: value

  @doc false
  def on_exit(this) do
    if !(env("CI") || !this._buildResult) do
      %{ok: ok, singleTestId: single_test_id} = this._buildResult
      tty? = match?({:ok, _}, :io.columns())
      should_open = !coding_agent?() and tty? and (this._open == "always" or (!ok and this._open == "on-failure"))

      cond do
        should_open ->
          show_html_report(this._outputFolder, this._host, this._port, single_test_id)

        this._options[:_mode] == "test" and tty? ->
          # deviation: `mix playwright.show_report`, upstream's `npx playwright show-report`.
          relative_report_path =
            if this._outputFolder == standalone_default_folder(),
              do: "",
              else: " " <> Path.relative_to_cwd(this._outputFolder)

          host_arg = if this._host, do: " --host #{this._host}", else: ""
          port_arg = if this._port, do: " --port #{this._port}", else: ""
          write_line("")
          write_line("To open last HTML report run:")

          write_line(
            IO.ANSI.cyan() <>
              "\n  mix playwright.show_report#{relative_report_path}#{host_arg}#{port_arg}\n" <> IO.ANSI.reset()
          )

        true ->
          :ok
      end
    end

    :ok
  end

  # Elixir only: ExUnit's events, as `Playwright.Test.JSONFormatter` takes them.

  @impl true
  def handle_cast({:suite_started, _opts}, this), do: {:noreply, %{this | start_time: System.os_time(:millisecond)}}

  # An excluded test is not part of the run, as upstream's filtered-out test.
  def handle_cast({:test_finished, %ExUnit.Test{state: {:excluded, _}}}, this), do: {:noreply, this}

  def handle_cast({:test_finished, %ExUnit.Test{} = test}, this) do
    result = Report.take_result(this.table, test)
    {:noreply, %{this | tests: [Report.test_case(this, test, result, System.os_time(:millisecond)) | this.tests]}}
  end

  # onError: a failed `setup_all`, as upstream's failed global setup.
  def handle_cast({:module_finished, %ExUnit.TestModule{state: {:failed, failures}} = module}, this),
    do: {:noreply, on_error(this, GitHubFormatter.format_error({module, failures}))}

  def handle_cast({:suite_finished, times_us}, this) do
    # onBegin with the run's suite, known once the tests ran.
    this = on_begin(this, %{suites: Report.project_suites(Enum.reverse(this.tests))})
    # The run's duration, as ExUnit's "Finished in" (load included).
    duration = (times_us.run + (times_us[:load] || 0)) / 1000
    status = if Enum.any?(this.tests, &(&1.outcome == "unexpected")), do: "failed", else: "passed"
    this = on_end(this, %{status: status, startTime: this.start_time, duration: duration})
    on_exit(this)
    {:noreply, this}
  end

  def handle_cast(_event, this), do: {:noreply, this}

  # isHtmlReportOption  -- in `get_html_report_option_process_env/0`

  @doc false
  def report_folder_from_env do
    # Note: PLAYWRIGHT_HTML_REPORT is for backwards compatibility.
    env_value = env("PLAYWRIGHT_HTML_OUTPUT_DIR") || env("PLAYWRIGHT_HTML_REPORT")
    if env_value, do: Path.expand(env_value)
  end

  @doc false
  def get_html_report_option_process_env do
    # Note: PW_TEST_HTML_REPORT_OPEN is for backwards compatibility.
    html_open_env = env("PLAYWRIGHT_HTML_OPEN") || env("PW_TEST_HTML_REPORT_OPEN")

    cond do
      !html_open_env ->
        nil

      html_open_env not in @html_report_options ->
        write_line(
          IO.ANSI.red() <>
            "Configuration Error: HTML reporter Invalid value for PLAYWRIGHT_HTML_OPEN: #{html_open_env}. " <>
            "Valid values are: #{Enum.join(@html_report_options, ", ")}" <> IO.ANSI.reset()
        )

        nil

      true ->
        html_open_env
    end
  end

  @doc false
  def parse_boolean_env_var(name) do
    case System.get_env(name) do
      value when value in ["false", "0"] -> false
      value when value in [nil, ""] -> nil
      _value -> true
    end
  end

  @doc false
  def standalone_default_folder, do: report_folder_from_env() || Path.expand("playwright-report")

  @doc false
  def resolve_report_folder(report_path) do
    cond do
      File.dir?(report_path) ->
        report_path

      File.regular?(report_path) and String.ends_with?(String.downcase(report_path), ".zip") ->
        extract_report_zip(report_path)

      true ->
        raise ~s(No report found at "#{report_path}")
    end
  end

  @doc false
  # deviation: the temporary folder stays (Node removes it as its process exits).
  def extract_report_zip(zip_path) do
    temp_dir = Path.join(System.tmp_dir!(), "playwright-show-report-#{System.unique_integer([:positive])}")
    File.mkdir_p!(temp_dir)

    # `extractZip(zipPath, { dir: tempDir })`: its entries checked (`Playwright.Test.SafeFs`).
    result =
      try do
        Playwright.Test.SafeFs.extract_zip!(zip_path, temp_dir)
      rescue
        e in RuntimeError -> {:error, e.message}
      end

    case result do
      {:ok, _files} ->
        :ok

      {:error, reason} ->
        File.rm_rf(temp_dir)

        raise ~s(Failed to extract report from "#{zip_path}": #{if is_binary(reason), do: reason, else: inspect(reason)})
    end

    if !File.regular?(Path.join(temp_dir, "index.html")) do
      File.rm_rf(temp_dir)
      raise ~s(No "index.html" found at the top level of "#{zip_path}")
    end

    temp_dir
  end

  @doc """
  Upstream's `showHTMLReport`: serves the report in `report_folder` (a folder, or a `.zip` of
  one; `nil` for the default folder) on `host` (`"localhost"`) and `port` (`9323` if free, else
  any), opens it in the browser, at the test `test_id` if given, and serves until the VM stops.
  `mix playwright.show_report` calls it.
  """
  @spec show_html_report(Path.t() | nil, String.t() | nil, pos_integer() | nil, String.t() | nil) :: no_return()
  def show_html_report(report_folder, host \\ nil, port \\ nil, test_id \\ nil) do
    requested_path = report_folder || standalone_default_folder()

    folder =
      try do
        resolve_report_folder(requested_path)
      rescue
        error in RuntimeError ->
          write_line(IO.ANSI.red() <> error.message <> IO.ANSI.reset())
          exit({:shutdown, 1})
      end

    # HMR: watch builds serve the html-reporter through an embedded Vite dev server  -- not ported
    url = Playwright.Test.ReportServer.serve_folder(folder, host || "localhost", port, if(!port, do: 9323))
    write_line("")
    write_line(IO.ANSI.cyan() <> "  Serving HTML report at #{url}. Press Ctrl+C to quit." <> IO.ANSI.reset())
    url = if test_id, do: url <> "#?testId=#{test_id}", else: url
    url = String.replace(url, "0.0.0.0", "localhost")
    if !coding_agent?(), do: open_url(url)
    Process.sleep(:infinity)
  end

  # serveHtmlReportWithHMR  -- not ported: upstream's watch builds only

  # class Base64Encoder  -- not ported: the zip is encoded at once (`Base.encode64/1`)

  @doc false
  def is_text_content_type(content_type),
    do: String.starts_with?(content_type, "text/") or String.starts_with?(content_type, "application/json")

  @doc false
  # deviation: a chunk is a binary, read as UTF-8 with its invalid bytes replaced (U+FFFD), as
  # `chunk.toString('utf-8')` reads a Buffer.
  def stdio_attachment(chunk, type),
    do: %{name: type, contentType: "text/plain", body: String.replace_invalid(chunk), _string: true}

  @doc false
  def dedupe_steps(steps) do
    {result, _last} =
      Enum.reduce(steps, {[], nil}, fn step, {result, last_result} ->
        can_dedupe = !step.error and step.duration >= 0 and !!step[:location][:file] and step.steps == []
        last_step = last_result && last_result.step

        if can_dedupe and last_step != nil and step.category == last_step.category and step.title == last_step.title and
             step.subtitle == last_step.subtitle and step.location == last_step.location do
          [last | rest] = result
          last = %{last | count: last.count + 1, duration: last.duration + step.duration}
          {[last | rest], last}
        else
          last_result = %{step: step, count: 1, duration: step.duration}
          {[last_result | result], if(can_dedupe, do: last_result)}
        end
      end)

    Enum.reverse(result)
  end

  @doc false
  # `steps_in_file`: `%{file => [{step_key, line, column}]}`, returns `%{step_key => snippet}`
  # (upstream sets `step.snippet` on the steps it holds).
  def create_snippets(steps_in_file) do
    for {file, steps} <- steps_in_file,
        {:ok, source} <- [File.read(file)],
        source = source <> "\n//",
        lines = length(String.split(source, "\n")),
        highlighted_lines = String.split(code_frame(source, lines, 1, lines, 0, nil), "\n"),
        line_with_arrow = List.last(highlighted_lines),
        {key, line, column} <- steps,
        # Don't bother with snippets that have less than 3 lines.
        not (line < 2 or line >= lines),
        into: %{} do
      # Cut out snippet.
      snippet_lines = Enum.slice(highlighted_lines, (line - 2)..line//1)
      # Relocate arrow. deviation: no column (`0`) keeps the arrow at the line's start.
      {index, _} = :binary.match(line_with_arrow, "^")

      shifted_arrow =
        binary_part(line_with_arrow, 0, index) <>
          String.duplicate(" ", max(column - 1, 0)) <>
          binary_part(line_with_arrow, index, byte_size(line_with_arrow) - index)

      # Insert arrow line.
      {key, snippet_lines |> List.insert_at(2, shifted_arrow) |> Enum.join("\n")}
    end
  end

  @doc false
  def create_error_codeframe(message, location) do
    case File.read(location.file) do
      {:ok, source} ->
        message = message |> StringUtils.strip_ansi_escapes() |> String.split("\n") |> hd()
        code_frame(source <> "\n//", location.line, location[:column], 100, 100, if(message != "", do: message))

      {:error, _} ->
        nil
    end
  end

  # isomorphic/codeFrame.ts `codeFrame`, without colors (upstream's highlighting is for JS).
  defp code_frame(source, line, column, lines_above, lines_below, message) do
    raw_lines = String.split(source, ~r/\r\n|[\n\r\x{2028}\x{2029}]/u)
    first = max(line - lines_above, 1)
    last = min(line + lines_below, length(raw_lines))
    width = String.length(to_string(last))
    column = column || 0

    frame =
      Enum.flat_map(first..last//1, fn line_number ->
        raw_line = Enum.at(raw_lines, line_number - 1)
        marked? = line_number == line
        gutter = " #{String.pad_leading(to_string(line_number), width)} |"
        text = if(marked?, do: ">", else: " ") <> gutter <> if(raw_line != "", do: " " <> raw_line, else: "")

        if marked? and column != 0 do
          spacing = raw_line |> String.slice(0, column - 1) |> String.replace(~r/[^\t]/, " ")
          message = if message, do: " " <> message, else: ""
          [text, " " <> " #{String.duplicate(" ", width)} |" <> " " <> spacing <> "^" <> message]
        else
          [text]
        end
      end)

    Enum.join(frame, "\n")
  end

  defp write_line(line), do: IO.puts(line)

  # `html_report`'s keys by upstream's names (`attachments_base_url` is `attachmentsBaseURL`).
  defp camelize(:attachments_base_url), do: :attachmentsBaseURL

  defp camelize(key) do
    [first | rest] = key |> Atom.to_string() |> String.split("_")
    String.to_atom(first <> Enum.map_join(rest, &String.capitalize/1))
  end

  # Elixir only: an environment variable, `nil` when unset or empty (JS's falsy `''`).
  defp env(name) do
    case System.get_env(name) do
      value when value in [nil, ""] -> nil
      value -> value
    end
  end

  # utils/env.ts `isCodingAgent`.
  defp coding_agent?, do: env("CLAUDECODE") != nil or env("COPILOT_CLI") != nil

  # The `open` package's `open(url)`.
  defp open_url(url) do
    {command, args} =
      case :os.type() do
        {:unix, :darwin} -> {"open", [url]}
        {:win32, _} -> {"cmd", ["/c", "start", "", url]}
        _unix -> {"xdg-open", [url]}
      end

    if executable = System.find_executable(command), do: System.cmd(executable, args, stderr_to_stdout: true)
    :ok
  rescue
    _ -> :ok
  end
end

defmodule Playwright.Test.HTMLFormatter.HtmlBuilder do
  @moduledoc false
  # `HtmlBuilder`: the report of the reporter API's project suites (`Playwright.Test.Report`):
  # `report.json` and a JSON file per test file in a zip, base64-encoded into `index.html`; the
  # attachments in `data/`, the trace viewer in `trace/`.

  alias Playwright.Isomorphic.MimeType
  alias Playwright.Isomorphic.StringUtils
  alias Playwright.Test.HTMLFormatter
  alias Playwright.Test.TestInfo

  # constructor
  @doc false
  def new(config, output_dir, attachments_base_url, do_not_inline_assets, options) do
    File.mkdir_p!(output_dir)

    %{
      _config: config,
      _reportFolder: output_dir,
      # `_stepsInFile` and `_hasTraces` are what `_create_test_entry/3` returns.
      _dataZipFile: [],
      _attachmentsBaseURL: attachments_base_url,
      _options: options,
      _doNotInlineAssets: do_not_inline_assets
    }
  end

  @doc false
  def build(this, metadata, project_suites, result, top_level_errors, machines) do
    {entries, this} =
      Enum.flat_map_reduce(project_suites, this, fn project_suite, this ->
        project_name = project_suite.project.name

        Enum.map_reduce(project_suite.suites, this, fn file_suite, this ->
          file_name = _relative_location(this, file_suite.location).file
          {_create_entry_for_suite(this, project_name, file_suite, file_name, true), this}
        end)
      end)

    # The file entries in their order, those of a file merged (`data`).
    data =
      Enum.reduce(entries, [], fn {file_id, file_name, test_entries}, data ->
        case List.keyfind(data, file_id, 0) do
          nil ->
            data ++ [{file_id, file_name, test_entries}]

          {^file_id, ^file_name, earlier} ->
            List.keyreplace(data, file_id, 0, {file_id, file_name, earlier ++ test_entries})
        end
      end)

    # Each test entry is `{test_case, test_case_summary, steps_in_file, has_traces}`.
    all_entries = Enum.flat_map(data, fn {_id, _name, test_entries} -> test_entries end)
    has_traces = Enum.any?(all_entries, &elem(&1, 3))

    snippets =
      if this._options[:noSnippets],
        do: %{},
        else:
          all_entries
          |> Enum.flat_map(&elem(&1, 2))
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
          |> HTMLFormatter.create_snippets()

    files =
      for {file_id, file_name, test_entries} <- data do
        tests = for {test_case, _summary, _steps, _traces} <- test_entries, do: put_snippets(test_case, snippets)
        summaries = for {_test_case, summary, _steps, _traces} <- test_entries, do: summary
        stats = Enum.reduce(summaries, empty_stats(), &count_outcome(&2, &1.outcome))
        stats = %{stats | ok: stats.unexpected + stats.flaky == 0}

        # testCaseSummaryComparator, a stable sort.
        summaries =
          Enum.sort_by(
            summaries,
            &(-(if(&1.outcome == "unexpected", do: 1000, else: 0) + if(&1.outcome == "flaky", do: 1, else: 0)))
          )

        {%{fileId: file_id, fileName: file_name, tests: tests},
         %{fileId: file_id, fileName: file_name, tests: summaries, stats: stats}}
      end

    ok = Enum.all?(files, fn {_file, summary} -> summary.stats.ok end)

    this =
      Enum.reduce(files, this, fn {test_file, summary}, this ->
        _add_data_file(this, summary.fileId <> ".json", test_file)
      end)

    html_report = %{
      metadata: metadata,
      startTime: result.startTime,
      duration: result.duration,
      files:
        files
        |> Enum.map(&elem(&1, 1))
        |> Enum.sort_by(&(-(&1.stats.unexpected * 1000 + &1.stats.flaky))),
      projectNames: Enum.map(project_suites, & &1.project.name),
      stats: Enum.reduce(files, empty_stats(), fn {_file, summary}, stats -> add_stats(stats, summary.stats) end),
      errors: Enum.map(top_level_errors, & &1.message),
      options: this._options,
      machines:
        for machine <- machines do
          %{
            duration: machine.result.duration,
            startTime: machine.result.startTime,
            tag: machine.config[:tags] || [],
            shardIndex: machine.config[:shard][:current]
          }
        end
    }

    this = _add_data_file(this, "report.json", html_report)

    single_test_id =
      if html_report.stats.total == 1 do
        [{%{tests: [test | _]}, _summary} | _] = files
        test.testId
      end

    report_index_file = _write_static_assets(this)

    # Copy trace viewer.
    if has_traces do
      trace_viewer_folder = vite_folder("traceViewer")
      trace_viewer_target_folder = Path.join(this._reportFolder, "trace")
      trace_viewer_assets_target_folder = Path.join(trace_viewer_target_folder, "assets")
      File.mkdir_p!(trace_viewer_assets_target_folder)

      for file <- File.ls!(trace_viewer_folder),
          not (String.ends_with?(file, ".map") or String.contains?(file, "watch") or String.contains?(file, "assets")),
          do: File.cp!(Path.join(trace_viewer_folder, file), Path.join(trace_viewer_target_folder, file))

      for file <- File.ls!(Path.join(trace_viewer_folder, "assets")),
          not (String.ends_with?(file, ".map") or String.contains?(file, "xtermModule")),
          do:
            File.cp!(
              Path.join([trace_viewer_folder, "assets", file]),
              Path.join(trace_viewer_assets_target_folder, file)
            )
    end

    _write_report_data(this, report_index_file)
    %{ok: ok, singleTestId: single_test_id}
  end

  defp count_outcome(stats, outcome) do
    stats =
      case outcome do
        "expected" -> %{stats | expected: stats.expected + 1}
        "skipped" -> %{stats | skipped: stats.skipped + 1}
        "unexpected" -> %{stats | unexpected: stats.unexpected + 1}
        "flaky" -> %{stats | flaky: stats.flaky + 1}
      end

    %{stats | total: stats.total + 1}
  end

  # `step.snippet` of each step of the test's results, by its key (`_create_test_step/3`).
  defp put_snippets(test_case, snippets) do
    %{
      test_case
      | results: Enum.map(test_case.results, &%{&1 | steps: Enum.map(&1.steps, fn s -> put_snippet(s, snippets) end)})
    }
  end

  defp put_snippet(step, snippets) do
    {key, step} = Map.pop(step, :_key)
    step = if snippet = snippets[key], do: Map.put(step, :snippet, snippet), else: step
    %{step | steps: Enum.map(step.steps, &put_snippet(&1, snippets))}
  end

  @doc false
  def _write_static_assets(this) do
    app_folder = vite_folder("htmlReport")
    report_index_file = Path.join(this._reportFolder, "index.html")
    html = File.read!(Path.join(app_folder, "index.html"))

    if this._doNotInlineAssets do
      File.write!(report_index_file, html)
      File.cp!(Path.join(app_folder, "report.js"), Path.join(this._reportFolder, "report.js"))
      File.cp!(Path.join(app_folder, "report.css"), Path.join(this._reportFolder, "report.css"))
    else
      js = File.read!(Path.join(app_folder, "report.js"))
      css = File.read!(Path.join(app_folder, "report.css"))

      html =
        Regex.replace(
          ~r/<script type="module"[^>]*><\/script>/,
          html,
          fn _ -> ~s(<script type="module">#{js}</script>) end,
          global: false
        )

      html =
        Regex.replace(~r/<link rel="stylesheet"[^>]*>/, html, fn _ -> "<style type='text/css'>#{css}</style>" end,
          global: false
        )

      File.write!(report_index_file, html)
    end

    report_index_file
  end

  @doc false
  def _write_report_data(this, file_path) do
    {:ok, {_name, zip}} = :zip.create(~c"report.zip", Enum.reverse(this._dataZipFile), [:memory])

    File.write!(
      file_path,
      ["<template id=\"playwrightReportBase64\">data:application/zip;base64,", Base.encode64(zip), "</template>"],
      [:append]
    )
  end

  @doc false
  def _add_data_file(this, file_name, data),
    do: %{this | _dataZipFile: [{String.to_charlist(file_name), stringify(data)} | this._dataZipFile]}

  @doc false
  # The file's id, name and test entries.
  def _create_entry_for_suite(this, project_name, suite, file_name, deep) do
    file_id = binary_part(TestInfo.calculate_sha1(file_name), 0, 20)
    {file_id, file_name, _process_suite(this, suite, project_name, [], deep)}
  end

  @doc false
  def _process_suite(this, suite, project_name, path, deep) do
    new_path = path ++ [suite.title]

    Enum.flat_map(suite.entries, fn
      %{type: :test} = e -> [_create_test_entry(this, e, project_name, new_path)]
      e -> if deep, do: _process_suite(this, e, project_name, new_path, deep), else: []
    end)
  end

  @doc false
  # `{testCase, testCaseSummary, stepsInFile, hasTraces}`: upstream's builder fields
  # (`_stepsInFile`, `_hasTraces`) of this entry.
  def _create_test_entry(this, test, project_name, path) do
    duration = Enum.reduce(test.results, 0, &(&1.duration + &2))
    location = _relative_location(this, test.location)
    path = path |> Enum.drop(1) |> Enum.filter(&(&1 != ""))

    {results, {steps_in_file, has_traces}} =
      Enum.map_reduce(test.results, {[], false}, fn r, {steps_in_file, has_traces} ->
        {result, result_steps, result_traces} = _create_test_result(this, test, r)
        {result, {steps_in_file ++ result_steps, has_traces or result_traces}}
      end)

    outcome = test.outcome
    ok = outcome in ["expected", "flaky"]
    annotations = _serialize_annotations(test.annotations)
    # Do not include zero.
    repeat_each_index = if test.repeatEachIndex != 0, do: test.repeatEachIndex

    test_case = %{
      testId: test.id,
      title: test.title,
      projectName: project_name,
      location: location,
      duration: duration,
      annotations: annotations,
      tags: Enum.uniq(test.tags),
      outcome: outcome,
      path: path,
      results: results,
      repeatEachIndex: repeat_each_index,
      ok: ok
    }

    test_case_summary = %{
      testId: test.id,
      title: test.title,
      projectName: project_name,
      location: location,
      duration: duration,
      annotations: annotations,
      tags: Enum.uniq(test.tags),
      outcome: outcome,
      path: path,
      ok: ok,
      repeatEachIndex: repeat_each_index,
      results:
        for result <- results do
          %{
            attachments: for(a <- result.attachments, do: %{name: a.name, contentType: a.contentType, path: a[:path]}),
            startTime: result.startTime,
            workerIndex: result.workerIndex
          }
        end
    }

    {test_case, test_case_summary, steps_in_file, has_traces}
  end

  @doc false
  # The serialized attachments, and whether one is a trace (`_hasTraces`).
  def _serialize_attachments(this, attachments) do
    {serialized, _last} =
      Enum.reduce(attachments, {[], nil}, fn a, {acc, last_attachment} ->
        cond do
          a.name in ["stdout", "stderr"] and a.contentType == "text/plain" and a[:_string] == true ->
            body = StringUtils.strip_ansi_escapes(a.body)

            if last_attachment && last_attachment.name == a.name && last_attachment.contentType == a.contentType do
              [last | rest] = acc
              last = %{last | body: last.body <> body}
              {[last | rest], last}
            else
              a = %{name: a.name, contentType: a.contentType, body: body}
              {[a | acc], a}
            end

          a[:path] ->
            file_name =
              case File.read(a.path) do
                {:ok, buffer} ->
                  sha1 = TestInfo.calculate_sha1(buffer) <> Path.extname(a.path)
                  File.mkdir_p!(Path.join(this._reportFolder, "data"))
                  File.write!(Path.join([this._reportFolder, "data", sha1]), buffer)
                  this._attachmentsBaseURL <> sha1

                {:error, _} ->
                  a.path
              end

            {[%{name: a.name, contentType: a.contentType, path: file_name, body: a[:body]} | acc], nil}

          is_binary(a[:body]) ->
            {[serialize_body(this, a) | acc], nil}

          true ->
            {[%{name: a.name, contentType: a.contentType} | acc], nil}
        end
      end)

    {Enum.reverse(serialized), Enum.any?(attachments, &(&1.name == "trace"))}
  end

  # A `Buffer` body: its text for a text content type (`a.body.toString(charset || 'utf-8')`, the
  # charset `/charset=(.*)/`'s), else (or for an encoding Node doesn't know) a file in `data/`.
  defp serialize_body(this, a) do
    with true <- HTMLFormatter.is_text_content_type(a.contentType),
         {:ok, body} <- buffer_to_string(a.body, charset(a.contentType)) do
      %{name: a.name, contentType: a.contentType, body: body}
    else
      _ -> serialize_body_file(this, a)
    end
  end

  defp charset(content_type) do
    case Regex.run(~r/charset=(.*)/, content_type) do
      [_, charset] -> charset
      nil -> nil
    end
  end

  @doc false
  # Node's `buf.toString(encoding)` for its encodings (case-insensitive): `{:ok, text}`, else
  # `:error` (Node's "Unknown encoding" throws). UTF-8 replaces invalid bytes (U+FFFD); `ascii` unsets
  # each byte's high bit, then reads it as `latin1`; `utf16le` drops an odd last byte.
  def buffer_to_string(body, nil), do: buffer_to_string(body, "utf-8")

  def buffer_to_string(body, encoding) do
    case String.downcase(encoding) do
      utf8 when utf8 in ["utf8", "utf-8"] ->
        {:ok, String.replace_invalid(body)}

      latin1 when latin1 in ["latin1", "binary"] ->
        {:ok, :unicode.characters_to_binary(body, :latin1)}

      "ascii" ->
        {:ok, :unicode.characters_to_binary(for(<<byte <- body>>, into: "", do: <<Bitwise.band(byte, 0x7F)>>), :latin1)}

      utf16 when utf16 in ["utf16le", "utf-16le", "ucs2", "ucs-2"] ->
        utf16le_to_string(body)

      "base64" ->
        {:ok, Base.encode64(body)}

      "base64url" ->
        {:ok, Base.url_encode64(body, padding: false)}

      "hex" ->
        {:ok, Base.encode16(body, case: :lower)}

      _unknown ->
        :error
    end
  end

  defp utf16le_to_string(body) do
    even = binary_part(body, 0, byte_size(body) - rem(byte_size(body), 2))

    case :unicode.characters_to_binary(even, {:utf16, :little}) do
      text when is_binary(text) -> {:ok, text}
      # deviation: a lone surrogate (a JS string may hold one, JSON can't): a file.
      _error -> :error
    end
  end

  defp serialize_body_file(this, a) do
    File.mkdir_p!(Path.join(this._reportFolder, "data"))

    extension =
      case TestInfo.sanitize_for_file_path(String.replace_prefix(Path.extname(a.name), ".", "")) do
        # deviation: isomorphic `getExtensionForMimeType` for the `mime` package's `getExtension`.
        "" -> MimeType.get_extension_for_mime_type(a.contentType)
        extension -> extension
      end

    sha1 = TestInfo.calculate_sha1(a.body) <> "." <> extension
    File.write!(Path.join([this._reportFolder, "data", sha1]), a.body)
    %{name: a.name, contentType: a.contentType, path: this._attachmentsBaseURL <> sha1}
  end

  @doc false
  def _serialize_annotations(annotations) do
    # Annotations can be pushed directly, with a wrong type.
    for a <- annotations do
      %{
        type: a.type,
        description: if(a[:description] != nil, do: to_string(a.description)),
        location: if(location = a[:location], do: %{file: location.file, line: location.line, column: location.column})
      }
    end
  end

  @doc false
  # The result, its steps in files (`_stepsInFile`) and whether it has a trace (`_hasTraces`).
  def _create_test_result(this, test, result) do
    stdio =
      Enum.map(result.stdout, &HTMLFormatter.stdio_attachment(&1, "stdout")) ++
        Enum.map(result.stderr, &HTMLFormatter.stdio_attachment(&1, "stderr"))

    {attachments, has_traces} = _serialize_attachments(this, result.attachments ++ stdio)

    {steps, steps_in_file} =
      result.steps
      |> HTMLFormatter.dedupe_steps()
      |> Enum.map_reduce([], fn s, acc ->
        {step, step_steps} = _create_test_step(this, s, result)
        {step, acc ++ step_steps}
      end)

    test_result = %{
      duration: result.duration,
      startTime: iso_string(result.startTime),
      retry: result.retry,
      steps: steps,
      errors:
        for error <- format_result_failure(test, result) do
          %{
            message: error.message,
            codeframe: if(error[:location], do: HTMLFormatter.create_error_codeframe(error.message, error.location))
          }
        end,
      status: result.status,
      annotations: _serialize_annotations(result.annotations),
      attachments: attachments,
      workerIndex: result.workerIndex
    }

    {test_result, steps_in_file, has_traces}
  end

  # base.ts `formatResultFailure`. deviation: an error's message is ExUnit's formatted text
  # (`formatError`'s message and stack), at its location in your code.
  defp format_result_failure(test, result) do
    expected_to_fail =
      if result.status == "passed" and test.expectedStatus == "failed",
        do: [%{message: IO.ANSI.red() <> "Expected to fail, but passed." <> IO.ANSI.reset()}],
        else: []

    # 'Test was interrupted.'  -- never: no interruption
    expected_to_fail ++ result.errors
  end

  @doc false
  # The step and its steps in files (`{file, {key, line, column}}`, `_stepsInFile`), its key
  # for its snippet.
  def _create_test_step(this, deduped_step, result) do
    %{step: step, duration: duration, count: count} = deduped_step
    skipped = Enum.find(step[:annotations] || [], &(&1.type == "skip"))
    title = step.title

    title =
      if skipped,
        do: "#{title} (skipped#{if skipped[:description], do: ": " <> skipped.description, else: ""})",
        else: title

    {steps, steps_in_file} =
      step.steps
      |> HTMLFormatter.dedupe_steps()
      |> Enum.map_reduce([], fn s, acc ->
        {child, child_steps} = _create_test_step(this, s, result)
        {child, acc ++ child_steps}
      end)

    key = make_ref()

    test_step = %{
      title: title,
      subtitle: step[:subtitle],
      startTime: iso_string(step.startTime),
      duration: duration,
      steps: steps,
      # deviation: an attachment not found is left out (upstream throws).
      attachments:
        for(
          a <- step[:attachments] || [],
          index = Enum.find_index(result.attachments, &(&1 == a)),
          index != nil,
          do: index
        ),
      location: _relative_location(this, step[:location]),
      error: step.error && step.error[:message],
      count: count,
      skipped: !!skipped,
      _key: key
    }

    steps_in_file =
      if location = step[:location],
        do: [{location.file, {key, location.line, location[:column] || 0}} | steps_in_file],
        else: steps_in_file

    {test_step, steps_in_file}
  end

  @doc false
  def _relative_location(_this, nil), do: nil

  def _relative_location(this, location) do
    file = location.file |> Path.expand() |> Path.relative_to(this._config.rootDir, force: true)
    %{file: file, line: location.line, column: location[:column] || 0}
  end

  defp empty_stats, do: %{total: 0, expected: 0, unexpected: 0, flaky: 0, skipped: 0, ok: true}

  defp add_stats(stats, delta) do
    %{
      stats
      | total: stats.total + delta.total,
        skipped: stats.skipped + delta.skipped,
        expected: stats.expected + delta.expected,
        unexpected: stats.unexpected + delta.unexpected,
        flaky: stats.flaky + delta.flaky,
        ok: stats.ok and delta.ok
    }
  end

  # The report app in the driver's package (`require.resolve('playwright-core')`), also an
  # `executable:` CLI's (`Playwright.Driver.core_package_dir/1`).
  defp vite_folder(name) do
    opts = Application.get_env(:playwright, :driver, [])
    Playwright.Driver.ensure_installed(opts)
    folder = Path.join([Playwright.Driver.core_package_dir(opts), "lib", "vite", name])
    if !File.dir?(folder), do: raise("Playwright.Test.HTMLFormatter: the driver has no #{name} at #{folder}")
    folder
  end

  # `Date.prototype.toISOString`.
  defp iso_string(ms), do: ms |> round() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  # `JSON.stringify(data)`: `nil` is `undefined`, left out.
  defp stringify(data), do: JSON.encode!(json_value(data))

  defp json_value(%{} = map) when not is_struct(map),
    do: for({key, value} <- map, value != nil, into: %{}, do: {key, json_value(value)})

  defp json_value(list) when is_list(list), do: Enum.map(list, &json_value/1)
  # Elixir only: text, as a JS string is, its bytes that aren't UTF-8 replaced (U+FFFD).
  defp json_value(binary) when is_binary(binary), do: String.replace_invalid(binary)
  defp json_value(value), do: value
end
