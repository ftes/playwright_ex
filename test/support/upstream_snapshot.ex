# Copyright Microsoft Corporation. All rights reserved.
# Ported to Elixir and modified by the playwright_ex authors.
# SPDX-License-Identifier: Apache-2.0

defmodule Playwright.UpstreamSnapshot do
  @upstream "packages/playwright/src/matchers/toMatchSnapshot.ts"
  @moduledoc """
  The test runner's `expect(buffer).toMatchSnapshot(name, options)` (`#{@upstream}`) for the
  mirrored specs: `to_match_snapshot(buffer, name, options)` inside a test of a module with
  `@upstream "tests/<path>.spec.ts"`.

  The snapshot path follows upstream's `tests/library/playwright.config.ts`
  `snapshotPathTemplate` (`{testFileDir}/{testFileName}-snapshots/{arg}-${browserName}{ext}`,
  `testInfo._resolveSnapshotPaths`): `to_match_snapshot(buffer, "grid-cell-1.png")` in
  `tests/page/page-screenshot.spec.ts` compares against upstream's
  `tests/page/page-screenshot.spec.ts-snapshots/grid-cell-1-chromium.png` (no platform suffix).

  The comparison is the library's `Playwright.Utils.Comparators.get_comparator/1`, whose image
  comparison is upstream's own (`utils.getComparator(mimeType)` of the driver package, as
  upstream's `tests/config/comparator.ts` requires it), so `threshold`, `maxDiffPixels`,
  `maxDiffPixelRatio` and `comparator` (options with the JS keys) behave as upstream's.

  Deviations: there is no `updateSnapshots`, a missing snapshot fails (the runner's `"none"`
  mode). On a mismatch the `-actual` and `-diff` files are written to a temp dir named in the
  failure. `.not`, string snapshots and anonymous (index-named) snapshots are not ported (unused).

  The specs' other image helpers: `compare_pngs/3` (`tests/config/comparator.ts`), and on the
  library's Node bridge (`Playwright.Utils.Comparators.eval!/2`) `compare/2` (`utils.compare`) and
  `decode_image/2` (`utils.decodeWebp`, `PNG.sync.read`).
  """

  import ExUnit.Assertions

  alias Playwright.Utils.Comparators

  @decode_js """
  const [type, path] = args;
  const buffer = fs.readFileSync(path);
  const { width, height, data } = type === 'webp' ? utils.decodeWebp(buffer) : require(utilsBundle).PNG.sync.read(buffer);
  out({ width, height, data: Buffer.from(data).toString('base64') });
  """

  @count_js """
  const [path1, path2] = args;
  const { PNG } = require(utilsBundle);
  const [image1, image2] = [path1, path2].map(path => PNG.sync.read(fs.readFileSync(path)));
  out(utils.compare(image1.data, image2.data, null, image1.width, image2.height));
  """

  @doc "`expect(buffer).toMatchSnapshot(name, options)` of the calling module's `@upstream` spec."
  defmacro to_match_snapshot(buffer, name, options \\ quote(do: %{})) do
    spec = Module.get_attribute(__CALLER__.module, :upstream) || raise "to_match_snapshot/3 needs @upstream"

    quote do
      Playwright.UpstreamSnapshot.match!(unquote(spec), unquote(buffer), unquote(name), unquote(options))
    end
  end

  @doc false
  def match!(spec, received, name, options) do
    expected_path = snapshot_path(spec, name)
    options = Map.new(options)

    if options[:maxDiffPixels] != nil and options.maxDiffPixels < 0,
      do: raise("`maxDiffPixels` option value must be non-negative integer")

    if options[:maxDiffPixelRatio] != nil and (options.maxDiffPixelRatio < 0 or options.maxDiffPixelRatio > 1),
      do: raise("`maxDiffPixelRatio` option value must be between 0 and 1")

    if !File.exists?(expected_path), do: flunk("A snapshot doesn't exist at #{expected_path}.")

    ext = Path.extname(expected_path)

    case Comparators.get_comparator(mime_type(ext)).({:binary, received}, File.read!(expected_path), options) do
      nil ->
        true

      %{errorMessage: error_message} = result ->
        output_dir = write_outputs(expected_path, received, result[:diff])
        flunk("#{Path.basename(expected_path)}: #{error_message}\n\nOutput: #{output_dir}")
    end
  end

  # The `-actual` and `-diff` files of a mismatch, in a temp dir of their own.
  defp write_outputs(expected_path, received, diff) do
    output_dir = tmp_dir()
    base = Path.join(output_dir, Path.basename(expected_path, Path.extname(expected_path)))
    File.write!(base <> "-actual" <> Path.extname(expected_path), received)
    if diff, do: File.write!(base <> "-diff.png", diff)
    output_dir
  end

  @doc "`testInfo.snapshotPath(name)`: the upstream golden file for the current `BROWSER`."
  def snapshot_path(spec, name) do
    ext = Path.extname(name)
    base = String.slice(name, 0, String.length(name) - String.length(ext))
    browser_name = Playwright.TestBrowser.name()

    Path.join(
      Playwright.Upstream.dir(),
      "#{spec}-snapshots/#{Playwright.Test.TestInfo.sanitize_for_file_path(base)}-#{browser_name}#{ext}"
    )
  end

  @doc """
  `comparePNGs(actual, expected, options)` of upstream `tests/config/comparator.ts`: `nil` when
  the images match, else `%{errorMessage: _, diff: _}`.
  """
  def compare_pngs(actual, expected, options \\ %{}) do
    # Strict threshold by default in our tests.
    options = Map.merge(%{comparator: "ssim-cie94", threshold: 0}, Map.new(options))
    Comparators.get_comparator("image/png").({:binary, actual}, expected, options)
  end

  @doc """
  `utils.decodeWebp(buffer)` (`type` `:webp`) or `PNG.sync.read(buffer)` (`:png`):
  `%{width: _, height: _, data: rgba_binary}`.
  """
  def decode_image(type, buffer) when type in [:webp, :png] do
    dir = tmp_dir()

    try do
      %{"width" => width, "height" => height, "data" => data} = node!(@decode_js, [type, write!(dir, "image", buffer)])
      %{width: width, height: height, data: Base.decode64!(data)}
    after
      File.rm_rf!(dir)
    end
  end

  @doc """
  `utils.compare(image1.data, image2.data, null, image1.width, image2.height)` of two PNG buffers
  (`PNG.sync.read`), as upstream's specs call it: the number of different pixels.
  """
  def compare(png1, png2) do
    dir = tmp_dir()

    try do
      node!(@count_js, [write!(dir, "image1", png1), write!(dir, "image2", png2)])
    after
      File.rm_rf!(dir)
    end
  end

  defp mime_type(".png"), do: "image/png"
  defp mime_type(".jpg"), do: "image/jpeg"
  defp mime_type(".jpeg"), do: "image/jpeg"
  defp mime_type(".webp"), do: "image/webp"

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "playwright-snapshot-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    dir
  end

  defp write!(dir, name, buffer) do
    path = Path.join(dir, name)
    File.write!(path, buffer)
    path
  end

  defp node!(script, args), do: Comparators.eval!(script, args)
end
