defmodule Mix.Tasks.Playwright.Codegen do
  @shortdoc "Records browser actions as Elixir code (Playwright's codegen)"
  @moduledoc """
  Usage: `mix playwright.codegen [--target test|script] [-o FILE] [CODEGEN_OPTIONS...] [URL]`

  Opens a browser and Playwright's Inspector, as `npx playwright codegen` does, and writes what you
  do in the browser as Elixir: a `Playwright.Case` test module (`--target test`, the default) or a
  script that starts a driver and launches the browser (`--target script`, for `mix run`). Close
  the browser to finish.

  `-o FILE` (`--output`) writes the code to `FILE` as you record, and again at the end; without
  it, the code is printed when the browser closes. A test module is named after `FILE`
  (`test/checkout_test.exs` gives `CheckoutTest`), else `RecordedTest`.

  Other options go to the driver's `playwright codegen` as they are: `--browser firefox`,
  `--device "iPhone 13"`, `--viewport-size 1280,720`, `--color-scheme dark`, `--lang`,
  `--timezone`, `--geolocation`, `--load-storage FILE`, `--save-storage FILE`, `--save-har FILE`,
  `--test-id-attribute`, `--user-data-dir`, `--channel`, ... (`mix playwright.cli codegen --help`
  lists them). The context options among them become the test module's `use Playwright.Case`
  options, or the script's `Browser.new_context!/2` options.

      mix playwright.codegen http://localhost:4000
      mix playwright.codegen -o test/e2e/sign_up_test.exs --device "Pixel 7" http://localhost:4000
      mix playwright.codegen --target script -o record.exs playwright.dev

  The recorder runs in the driver, which writes its `jsonl` target (`--target jsonl`) to a
  temporary file, in a directory only you can read (it holds what you type, passwords too),
  removed at the end; this task turns that into Elixir with an Elixir port of upstream's JavaScript
  generator (`codegen/javascript.ts`). So the Inspector shows JSONL (its
  language menu has JavaScript and the others), not Elixir: read the Elixir in `FILE`. Its
  assertion tools, locator picking and pause work as in `npx playwright codegen`, but the `jsonl`
  target drops an aria snapshot assertion's snapshot: a test gets `Expect.to_match_aria_snapshot!/1`
  without it, which writes the snapshot on its first run (and fails that run), a script the
  assertion as a comment to paste the snapshot into from the Inspector's JavaScript.

  Installs the driver first if needed, as `mix playwright.cli` does.
  """
  use Mix.Task

  alias Playwright.Isomorphic.Codegen.ElixirLanguageGenerator
  alias Playwright.Runtime.PrivateTmpDir

  @poll_interval 250

  @impl true
  def run(argv) do
    # As `mix playwright.cli`: `:ssl` needs `:public_key`, which may be missing before compiling.
    Enum.each([:inets, :ssl], &Mix.ensure_application!/1)

    case record(argv) do
      0 -> :ok
      status -> exit({:shutdown, status})
    end
  end

  @doc false
  # Runs the recording, returns the CLI's exit status. `env:` adds driver environment variables,
  # `tmp_dir:` is where the recording's private directory goes (default `System.tmp_dir!/0`).
  def record(argv, opts \\ []) do
    {target, output, cli_args} = parse_args(argv)
    generator = ElixirLanguageGenerator.new(target, module: module_name(output))

    # The driver writes the recording (typed passwords too) with the default file mode, readable
    # by other users under a umask of 022: keep it in a directory only this user can read.
    dir = PrivateTmpDir.create!("playwright-codegen-", Keyword.get(opts, :tmp_dir, System.tmp_dir!()))

    try do
      jsonl_file = Path.join(dir, "recording.jsonl")
      if output, do: Mix.shell().info("Writing Elixir to #{output} as you record. Close the browser to finish.")

      task =
        Task.async(fn ->
          # A raise in the linked task would end this process before the `after` below.
          try do
            {:ok,
             Playwright.Driver.run_cli(["codegen", "--target=jsonl", "--output=#{jsonl_file}" | cli_args],
               env: Keyword.get(opts, :env, [])
             )}
          rescue
            e -> {:error, e, __STACKTRACE__}
          end
        end)

      {status, code} = poll(task, jsonl_file, generator, output, nil, nil)

      cond do
        code == nil -> Mix.shell().error("Nothing was recorded.")
        output == nil -> IO.write(code)
        true -> Mix.shell().info("Wrote #{output}")
      end

      status
    after
      File.rm_rf!(dir)
    end
  end

  # Translates the jsonl file whenever the driver rewrites it, until the CLI exits.
  defp poll(task, jsonl_file, generator, output, jsonl, code) do
    result = Task.yield(task, @poll_interval)
    {jsonl, code} = translate(jsonl_file, generator, output, jsonl, code)

    case result do
      {:ok, {:ok, status}} -> {status, code}
      {:ok, {:error, e, stacktrace}} -> reraise e, stacktrace
      nil -> poll(task, jsonl_file, generator, output, jsonl, code)
    end
  end

  defp translate(jsonl_file, generator, output, jsonl, code) do
    case File.read(jsonl_file) do
      {:ok, ^jsonl} ->
        {jsonl, code}

      {:ok, new_jsonl} ->
        new_code = generate(generator, new_jsonl)

        cond do
          # A file read while the driver writes it: try again on the next poll.
          new_code == nil -> {jsonl, code}
          new_code == code -> {new_jsonl, code}
          true -> {new_jsonl, write(output, new_code)}
        end

      {:error, _} ->
        {jsonl, code}
    end
  end

  defp generate(generator, jsonl) do
    ElixirLanguageGenerator.generate_from_jsonl(generator, jsonl)
  rescue
    _ in [JSON.DecodeError, MatchError] -> nil
  end

  defp write(nil, code), do: code

  defp write(output, code) do
    File.mkdir_p!(Path.dirname(output))
    File.write!(output, code)
    code
  end

  defp parse_args(argv), do: parse_args(argv, :test, nil, [])

  defp parse_args([], target, output, rest), do: {target, output, Enum.reverse(rest)}

  defp parse_args([flag, value | argv], target, output, rest) when flag in ["-o", "--output"],
    do: parse_args(["--output=" <> value | argv], target, output, rest)

  defp parse_args(["--target", value | argv], target, output, rest),
    do: parse_args(["--target=" <> value | argv], target, output, rest)

  defp parse_args(["--output=" <> value | argv], target, _output, rest), do: parse_args(argv, target, value, rest)
  defp parse_args(["-o=" <> value | argv], target, _output, rest), do: parse_args(argv, target, value, rest)

  defp parse_args(["--target=" <> value | argv], _target, output, rest) do
    target =
      case value do
        "test" -> :test
        "script" -> :script
        _ -> Mix.raise("mix playwright.codegen: --target must be test or script, got: #{inspect(value)}")
      end

    parse_args(argv, target, output, rest)
  end

  defp parse_args([arg | argv], target, output, rest), do: parse_args(argv, target, output, [arg | rest])

  # `test/e2e/sign_up_test.exs` gives `SignUpTest`.
  defp module_name(nil), do: "RecordedTest"

  defp module_name(output) do
    name = output |> Path.basename() |> Path.rootname() |> Macro.camelize()
    if Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*\z/, name), do: name, else: "RecordedTest"
  end
end
