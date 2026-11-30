defmodule Mix.Playwright.Notices do
  @moduledoc """
  The copyright header of a file derived from upstream (Apache-2.0, section 4): its upstream
  files' copyright lines, a line stating that it was ported and modified, and the license, as a
  comment block at the top of the file:

      # Copyright 2018 Google Inc. All rights reserved.
      # Modifications copyright (c) Microsoft Corporation.
      # Ported to Elixir and modified by the playwright_ex authors.
      # SPDX-License-Identifier: Apache-2.0

  The sources of a file are its modules' `@upstream` paths (`.ex` and `.exs` under `lib`, `dev`
  and `test`), else `@derived` below. The copyright lines are those at the start of each
  upstream file's leading comment; the license is that comment's (Apache-2.0 or MIT). The
  generators (`mix playwright.gen.api`, `mix playwright.gen.protocol`) put the header on
  what they write, `mix playwright.notices` on the other files, and `mix playwright.parity`
  checks both. `NOTICE` must name the copyright lines of every MIT source but Microsoft's.

  It also keeps the upstream runner files a version bump diffs (`runner_sources/0`, printed by
  `mix playwright.runner_sources`): those of `packages/playwright/` that a module names in its
  `@upstream` (a runner port, method-checked by `mix playwright.parity`) or that `@derived`
  lists, and `@watched`, which may also name files of `@watched_packages` (followed, never
  ported). Every such file that `lib/playwright/test.ex`, `lib/playwright/test/`,
  `lib/playwright/case.ex` or a runner port's file cites must be among them.
  """

  alias Mix.Tasks.Playwright.Parity

  @dirs ~w(lib dev test)
  @ported "Ported to Elixir and modified by the playwright_ex authors."
  @microsoft "Copyright (c) Microsoft Corporation."
  # `{lines, license}` of sources outside the Playwright repository.
  @jest {["Copyright (c) Meta Platforms, Inc. and affiliates."], "MIT"}
  # Upstream's docs (docs/src/api) have no headers: the repository's notice.
  @docs {[@microsoft], "Apache-2.0"}

  # Files derived from upstream without `@upstream` (parity does not compare them method by
  # method), path => upstream paths or `{lines, license}`. A runner port ported statement by
  # statement carries `@upstream` instead.
  @derived %{
    "lib/playwright/abort_error.ex" => ["packages/playwright-core/src/client/errors.ts"],
    "lib/playwright/playwright_error.ex" => ["packages/playwright-core/src/client/errors.ts"],
    "lib/playwright/target_closed_error.ex" => ["packages/playwright-core/src/client/errors.ts"],
    "lib/playwright/timeout_error.ex" => ["packages/playwright-core/src/client/errors.ts"],
    "lib/playwright/expect_error.ex" => ["packages/playwright/src/matchers/matcherHint.ts"],
    "lib/playwright/matchers/matcher_utils.ex" => @jest,
    "lib/playwright/test/test_info.ex" => ["packages/playwright/src/worker/testInfo.ts"]
  }
  # Upstream runner files `Playwright.Test` follows (cites, takes names, defaults or behaviour
  # from) without deriving a file from, path => why. With the runner ports' (`@upstream`) and
  # `@derived`'s runner files they are what a bump diffs (`runner_sources/0`); `check/1` fails on
  # a runner citation in none of them.
  @watched %{
    "packages/html-reporter/src/types.d.ts" => "the HTML report's JSON types (`HTMLReport`), which its app reads",
    "packages/playwright/src/common/config.ts" => "defaults (`defaultTimeout`, `snapshotPathTemplate`)",
    "packages/playwright/src/common/process.ts" => "the worker process the browser pool stands in for",
    "packages/playwright/src/common/testType.ts" => "the test API (`test.step`, `test.step.skip`, `test.slow`)",
    "packages/playwright/src/index.ts" => "fixtures, options and their defaults, the artifact recording",
    "packages/playwright/src/reporters/base.ts" =>
      "what the GitHub formatter uses of `TerminalReporter`, the JSON formatter's `resolveOutputFile`",
    "packages/playwright/src/runner/dispatcher.ts" => "worker reuse and stop after a failure (the pool)",
    "packages/playwright/src/util.ts" => "testInfo's path helpers (`sanitizeForFilePath`, `trimLongString`)",
    "packages/playwright/src/worker/timeoutManager.ts" => "the `setup_all` timeout and its error",
    "packages/playwright/src/worker/util.ts" => "testInfo's errors (`testInfoError`)",
    "packages/playwright/src/worker/workerMain.ts" => "output dir cleanup and `preserveOutput`",
    "packages/playwright/types/test.d.ts" => "the options' types and object forms",
    "packages/playwright/types/testReporter.d.ts" => "the JSON report's types (`JSONReport`)"
  }
  # The upstream package of the runner ports (`@upstream`) and `@derived` runner files: not the
  # matchers, which the ported diff covers (PORTING.md, "Where things go"), as it covers
  # `packages/isomorphic/` (`codegen/` included).
  @runner_packages ~w(packages/playwright/)
  @not_runner ~w(packages/playwright/src/matchers/)
  # Upstream packages the runner may follow (the HTML report's schema) but never ports: their
  # files go in `@watched` only. `Playwright.Upstream` must extract a file listed there.
  @watched_packages ~w(packages/html-reporter/)
  # The runner files whose upstream citations must be in `runner_sources/0` (and every runner
  # port's file).
  @runner_files ~w(lib/playwright/test.ex lib/playwright/case.ex lib/playwright/test/**/*.ex)
  @runner_citation ~r{packages/(?:playwright/(?:src|types)|html-reporter/src)/[\w./-]+\.tsx?}

  # The generated facade and the translations of its examples, from upstream's docs.
  @derived_dirs %{"lib/playwright/api/" => @docs, "test/examples/" => @docs}

  @header ~r/\A# [^\n]*[Cc]opyright[^\n]*\n(?:# [^\n]*\n)*?# SPDX-License-Identifier: [^\n]*\n\n/

  @doc "The files that may carry a header, relative to the project root."
  def files, do: Enum.flat_map(@dirs, &Path.wildcard("#{&1}/**/*.{ex,exs}"))

  @doc "Whether `source` is a generator's output: its first line after the header says so."
  def generated?(source), do: source |> strip() |> String.starts_with?("# This file is generated")

  @doc "`source` without its header."
  def strip(source), do: String.replace(source, @header, "", global: false)

  @doc """
  `source` of `path` with the header its sources give, replacing the one it has (none when it
  has no sources). `upstream` is the upstream checkout.
  """
  def put(upstream, path, source) do
    case header(upstream, path, source) do
      nil -> strip(source)
      header -> header <> strip(source)
    end
  end

  @doc "The header of `path`, or `nil`."
  def header(upstream, path, source) do
    case sources(path, source) do
      [] -> nil
      sources -> sources |> Enum.map(&notice(upstream, &1)) |> render()
    end
  end

  @doc "The sources of `path`: upstream paths and `{lines, license}`."
  def sources(path, source) do
    own =
      source
      |> Parity.elixir_modules_of(path)
      |> Enum.filter(& &1.declares_upstream)
      |> Enum.map(& &1.upstream)
      |> Enum.uniq()

    cond do
      own != [] -> own
      derived = @derived[path] -> List.wrap(derived)
      dir = Enum.find(Map.keys(@derived_dirs), &String.starts_with?(path, &1)) -> [@derived_dirs[dir]]
      true -> []
    end
  end

  @doc """
  The upstream runner files a version bump diffs (PORTING.md, "Bumping the pinned version"),
  sorted: those of `@runner_packages` that a module of `files` (`{path, source}`, default
  `files/0`) names in its `@upstream`, that `@derived` lists, and `watched` (`@watched`).
  """
  def runner_sources(files \\ read_files(), watched \\ Map.keys(@watched)) do
    marked = for {_path, upstream} <- upstreams(files), runner_source?(upstream), do: upstream
    derived = for {_, paths} <- @derived, is_list(paths), path <- paths, runner_source?(path), do: path
    Enum.sort(Enum.uniq(marked ++ derived ++ watched))
  end

  # `{file, upstream path}` of each module of `files` that declares `@upstream`.
  defp upstreams(files) do
    for {path, source} <- files,
        String.ends_with?(path, ".ex"),
        module <- Parity.elixir_modules_of(source, path),
        module.declares_upstream,
        do: {path, module.upstream}
  end

  defp runner_source?(path) do
    String.starts_with?(path, @runner_packages) and not String.starts_with?(path, @not_runner)
  end

  defp watched_only?(path), do: String.starts_with?(path, @watched_packages)

  defp read_files, do: for(path <- files(), do: {path, File.read!(path)})

  @doc false
  # Problems for runner `files` (`{path, source}`) citing an upstream runner file that `listed`
  # lacks, for `listed` paths that `upstream` lacks, for `watched` paths outside the runner's
  # packages, and for modules porting a file of `@watched_packages`.
  def check_runner_sources(upstream, files, listed, watched \\ Map.keys(@watched)) do
    unlisted =
      for {path, source} <- files,
          [cited] <- Regex.scan(@runner_citation, source),
          runner_source?(cited) or watched_only?(cited),
          cited not in listed,
          uniq: true do
        if watched_only?(cited),
          do: "#{path}: cites #{cited}, list it in Mix.Playwright.Notices @watched with a reason",
          else:
            "#{path}: cites #{cited}, port it with `@upstream` or list it in Mix.Playwright.Notices @watched with a reason"
      end

    ported =
      for {path, upstream} <- upstreams(files), watched_only?(upstream) do
        "#{path}: `@upstream \"#{upstream}\"`, but its package is followed, not ported: " <>
          "list the file in Mix.Playwright.Notices @watched instead"
      end

    outside =
      for path <- watched, not runner_source?(path), not watched_only?(path) do
        "#{path}: in Mix.Playwright.Notices @watched, but not a runner file " <>
          "(@runner_packages outside @not_runner, or @watched_packages)"
      end

    stale =
      for path <- listed, not File.regular?(Path.join(upstream, path)) do
        "#{path}: a runner source (a module's @upstream, or @derived or @watched in " <>
          "Mix.Playwright.Notices), but not found upstream: update that declaration, " <>
          "or add its directory to Playwright.Upstream's @paths"
      end

    unlisted ++ ported ++ outside ++ stale
  end

  @doc """
  Problems: files whose header is out of date, stale `@derived` paths, MIT notices missing from
  `NOTICE`, runner citations missing from `runner_sources/0` and its paths missing upstream.
  """
  def check(upstream) do
    notice = File.read!("NOTICE")
    files = read_files()

    headers =
      for {path, source} <- files, put(upstream, path, source) != source do
        fix = if generated?(source), do: "regenerate it", else: "run mix playwright.notices"
        "#{path}: copyright header out of date, #{fix}"
      end

    stale =
      for {path, _} <- @derived,
          not File.regular?(path),
          do: "#{path}: in Mix.Playwright.Notices @derived, but not found"

    mit =
      for {path, source} <- files,
          {lines, "MIT"} <- Enum.map(sources(path, source), &notice(upstream, &1)),
          line <- lines,
          not String.contains?(line, "Microsoft"),
          not String.contains?(notice, line),
          uniq: true,
          do: "NOTICE: missing #{inspect(line)} (MIT, #{path})"

    headers ++ stale ++ mit ++ check_runner_sources(upstream, runner_files(files), runner_sources(files))
  end

  # The files of `files` whose runner citations must be listed: `@runner_files`, and those of
  # the modules with a runner `@upstream` (or one of `@watched_packages`, to fail on it).
  defp runner_files(files) do
    paths = for pattern <- @runner_files, path <- Path.wildcard(pattern), do: path
    ports = for {path, upstream} <- upstreams(files), runner_source?(upstream) or watched_only?(upstream), do: path
    for {path, _} = file <- files, path in paths or path in ports, do: file
  end

  @doc "`{copyright lines, license}` of an upstream path (or a `{lines, license}` as is)."
  def notice(_upstream, {lines, license}), do: {lines, license}

  def notice(upstream, path) do
    file = Path.join(upstream, path)
    if not File.regular?(file), do: Mix.raise("notices: #{path} not found upstream")
    comment = leading_comment(File.read!(file))
    lines = Enum.filter(comment, &Regex.match?(~r/^(Modifications |Portions )?copyright\b/i, &1))
    text = Enum.join(comment, " ")

    # A file without a header, or without license text, is under upstream's root LICENSE (Apache-2.0)
    # and NOTICE (Microsoft's copyright), which we ship. Every header keeps a copyright line:
    # `strip/1` finds headers by it.
    license =
      if text =~ "Permission is hereby granted" or text =~ ~r/MIT license/i, do: "MIT", else: "Apache-2.0"

    {if(lines == [], do: [@microsoft], else: lines), license}
  end

  # The lines of the first `/* */` or `#` comment, past a shebang, without the comment marks.
  defp leading_comment(text) do
    lines = text |> String.split("\n") |> Enum.drop_while(&String.starts_with?(&1, "#!"))

    case lines do
      ["/*" <> _ | _] ->
        lines
        |> Enum.take_while(&(not String.contains?(&1, "*/")))
        |> Enum.map(&String.replace(&1, ~r/^\s*\/?\*+\s?/, ""))

      ["#" <> _ | _] ->
        lines |> Enum.take_while(&String.starts_with?(&1, "#")) |> Enum.map(&String.replace(&1, ~r/^#\s?/, ""))

      _ ->
        []
    end
    |> Enum.map(&String.trim/1)
  end

  defp render(notices) do
    lines = notices |> Enum.flat_map(&elem(&1, 0)) |> Enum.uniq()
    license = notices |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort() |> Enum.join(" AND ")
    Enum.map_join(lines ++ [@ported, "SPDX-License-Identifier: #{license}"], &"# #{&1}\n") <> "\n"
  end
end
