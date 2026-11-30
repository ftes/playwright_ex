# Copyright 2017 Google Inc. All rights reserved.
# Modifications copyright (c) Microsoft Corporation.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.Utils.Comparators do
  @upstream "packages/utils/comparators.ts"
  @moduledoc """
  Port of `#{@upstream}`: the comparators of `toMatchSnapshot` and `toHaveScreenshot`
  (`Playwright.Matchers.ToMatchSnapshot`). A Buffer is `{:binary, bytes}` and a string a binary
  (architecture: Value mapping); the expected value is the snapshot file's bytes. A comparator
  returns `nil` or `%{errorMessage: _}`, with `diff:` (PNG bytes) for images.

  Deviation (architecture: BEAM instead of JS runtime ports): what upstream does with libraries,
  decoding the images (pngjs, jpeg-js, the WebP decoder), comparing them (pixelmatch,
  `ssim-cie94`) and the text diff (`diff.createPatch`), runs in the driver package's own code
  (`lib/coreBundle.js`, `lib/utilsBundle.js`) on its Node.js (`Playwright.Driver`), so it is
  upstream's, not a port. That needs the cached package, which the `:executable` driver option
  doesn't give. No colors (`Playwright.Matchers.MatcherUtils`).
  """

  alias Playwright.Client.ClientHelper
  alias Playwright.Driver

  # export type ImageComparatorOptions, ComparatorResult, Comparator  -- not ported: type-only

  @doc false
  def get_comparator(mime_type) do
    cond do
      mime_type == "image/png" -> &compare_images("image/png", &1, &2, &3)
      mime_type == "image/jpeg" -> &compare_images("image/jpeg", &1, &2, &3)
      mime_type == "image/webp" -> &compare_images("image/webp", &1, &2, &3)
      mime_type == "text/plain" -> fn actual, expected, _options -> compare_text(actual, expected) end
      true -> fn actual, expected, _options -> compare_buffers_or_strings(actual, expected) end
    end
  end

  # const JPEG_JS_MAX_BUFFER_SIZE_IN_MB = 5 * 1024; // ~5 GB  -- not ported: decoding runs in the driver's Node

  @doc false
  def compare_buffers_or_strings(actual_buffer, expected_buffer) do
    cond do
      is_binary(actual_buffer) -> compare_text(actual_buffer, expected_buffer)
      !match?({:binary, _}, actual_buffer) -> %{errorMessage: "Actual result should be a Buffer or a string."}
      elem(actual_buffer, 1) != expected_buffer -> %{errorMessage: "Buffers differ"}
      true -> nil
    end
  end

  @compare_images_js """
  const [mimeType, actualPath, expectedPath, options, diffPath] = args;
  const result = utils.getComparator(mimeType)(fs.readFileSync(actualPath), fs.readFileSync(expectedPath), JSON.parse(options));
  if (result && result.diff)
    fs.writeFileSync(diffPath, result.diff);
  out(result ? { errorMessage: result.errorMessage, diff: !!result.diff } : null);
  """

  defp compare_images(mime_type, actual_buffer, expected_buffer, options) do
    if !match?({:binary, _}, actual_buffer) do
      %{errorMessage: "Actual result should be a Buffer."}
    else
      validate_buffer(expected_buffer, mime_type)
      {:binary, actual_buffer} = actual_buffer

      # deviation: decoding, padding to one size and pixelmatch / ssim-cie94 are upstream's own
      # code from here on (`utils.getComparator(mimeType)`), run by the driver's Node.
      with_files([actual_buffer, expected_buffer], fn [actual_path, expected_path], dir ->
        diff_path = Path.join(dir, "diff.png")
        options = options |> Map.new() |> Map.reject(fn {_key, value} -> value == nil end)

        case eval!(@compare_images_js, [mime_type, actual_path, expected_path, JSON.encode!(options), diff_path]) do
          :null ->
            nil

          %{"errorMessage" => error_message, "diff" => diff?} ->
            Map.reject(%{errorMessage: error_message, diff: if(diff?, do: File.read!(diff_path))}, &is_nil(elem(&1, 1)))
        end
      end)
    end
  end

  defp validate_buffer(buffer, mime_type) do
    cond do
      mime_type == "image/png" ->
        if !match?(<<137, 80, 78, 71, 13, 10, 26, 10, _::binary>>, buffer),
          do: raise("Could not decode expected image as PNG.")

      mime_type == "image/jpeg" ->
        if !match?(<<255, 216, _::binary>>, buffer), do: raise("Could not decode expected image as JPEG.")

      mime_type == "image/webp" ->
        # A WebP bitstream is a RIFF container tagged 'WEBP': "RIFF????WEBP".
        if !match?(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>, buffer),
          do: raise("Could not decode expected image as WEBP.")

      true ->
        :ok
    end
  end

  @create_patch_js """
  const [expectedPath, actualPath] = args;
  const { diff } = require(utilsBundle);
  out(diff.createPatch('file', fs.readFileSync(expectedPath, 'utf-8'), fs.readFileSync(actualPath, 'utf-8'), undefined, undefined, { context: 5 }));
  """

  defp compare_text(actual, expected_buffer) do
    if !is_binary(actual) do
      %{errorMessage: "Actual result should be a string"}
    else
      # expectedBuffer.toString('utf-8')
      expected = String.replace_invalid(expected_buffer)
      # Eliminate '\\ No newline at end of file'
      actual = if !String.ends_with?(actual, "\n"), do: actual <> "\n", else: actual
      expected = if !String.ends_with?(expected, "\n"), do: expected <> "\n", else: expected

      if expected == actual do
        nil
      else
        lines = expected |> create_patch(actual) |> String.split("\n")
        # colors.green, colors.red, colors.dim  -- not ported: no colors
        colored_lines = Enum.drop(lines, 4)
        error_message = Enum.join(colored_lines, "\n")
        %{errorMessage: error_message}
      end
    end
  end

  # `diff.createPatch('file', expected, actual, undefined, undefined, { context: 5 })`.
  defp create_patch(expected, actual) do
    with_files([expected, actual], fn [expected_path, actual_path], _dir ->
      eval!(@create_patch_js, [expected_path, actual_path])
    end)
  end

  # Writes `contents` to files in a directory of their own, removed after `fun`.
  defp with_files(contents, fun) do
    dir = Playwright.Runtime.PrivateTmpDir.create!("playwright-compare-")

    try do
      paths =
        for {content, index} <- Enum.with_index(contents) do
          path = Path.join(dir, "#{index}")
          # Exclusive: an existing entry (a planted symlink) fails the write, never followed.
          File.write!(path, content, [:exclusive])
          path
        end

      fun.(paths, dir)
    after
      File.rm_rf!(dir)
    end
  end

  @doc false
  # Elixir only: runs `script` on the driver's Node.js with `args`, `fs`, the driver package's
  # `utils` (`lib/coreBundle.js`), the `utilsBundle` path (`lib/utilsBundle.js`) and `out(value)`
  # (prints `value` as JSON) in scope, and returns the decoded output (`:null` for `null`). A
  # throw raises its message.
  def eval!(script, args) do
    {node, lib} =
      case Driver.ensure_installed() do
        {node, [cli | _]} ->
          # Absolute, as a relative `:cache_dir` gives relative paths: `System.cmd/3` looks a
          # relative program up on the PATH, and Node's `require` takes a relative path for a
          # package name.
          {Path.expand(node), Path.expand(Path.join(Path.dirname(cli), "lib"))}

        {_executable, []} ->
          raise "comparing images and text snapshots needs the driver's Node.js and package, which the " <>
                  ":executable driver option does not give (see Playwright.Driver)"
      end

    prelude = """
    const fs = require('fs');
    const [coreBundle, utilsBundle, ...args] = process.argv.slice(1);
    const { utils } = require(coreBundle);
    const out = value => process.stdout.write(JSON.stringify(value));
    try {
    """

    epilogue = """
    } catch (e) {
      process.stdout.write(JSON.stringify({ __error: String(e && e.message || e) }));
    }
    """

    argv = [Path.join(lib, "coreBundle.js"), Path.join(lib, "utilsBundle.js") | Enum.map(args, &to_string/1)]

    case System.cmd(node, ["-e", prelude <> script <> epilogue | argv]) do
      {output, 0} ->
        case ClientHelper.json_parse(output) do
          %{"__error" => message} -> raise message
          value -> value
        end

      {output, status} ->
        raise "the driver's Node.js exited with status #{status}: #{output}"
    end
  end
end
