defmodule Playwright.Matchers.ToMatchSnapshotTest do
  # `expect(value).toMatchSnapshot()` (`Expect.to_match_snapshot/2`), after upstream's runner spec
  # `tests/playwright-test/golden.spec.ts` (not in the registry: a runner spec): its tests that
  # exercise the matcher, under their names, run in a `Playwright.Test` test, where upstream runs
  # an inline test file. Upstream's `helper.ts` drops the snapshot suffix; here the path template
  # does. Not ported: TypeScript compilation, projects, retries, `snapshotDir` relative to a nested
  # test file, and the private `_comparator` option. Not async: `config :playwright, :test` is
  # global.
  use ExUnit.Case, async: false
  use Playwright.Test

  import ExUnit.CaptureIO

  alias Playwright.Expect
  alias Playwright.ExpectError
  alias Playwright.Test.TestInfo
  alias Playwright.Utils.Comparators

  @moduletag :tmp_dir

  # A 1x1 PNG and a different one (upstream's base64 literals).
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+P+/HgAFhAJ/wlseKgAAAABJRU5ErkJggg=="
       )
  @other_png Base.decode64!(
               "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVQYV2NgYAAAAAMAAWgmWQ0AAAAASUVORK5CYII="
             )
  @png_2x2 Base.decode64!(
             "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR42mP8z8AARAwMjDAGACwBA/9IB8FMAAAAAElFTkSuQmCC"
           )

  setup %{tmp_dir: tmp_dir} do
    put_config(
      snapshot_dir: tmp_dir,
      snapshot_path_template: "{snapshotDir}/{testFileDir}/{testFileName}-snapshots/{arg}{ext}"
    )

    %{snapshots: Path.join(tmp_dir, "playwright/matchers/to_match_snapshot_test.exs-snapshots")}
  end

  defp put_config(config) do
    previous = Application.get_env(:playwright, :test)
    Application.put_env(:playwright, :test, Keyword.merge(previous, config))
    on_exit(fn -> Application.put_env(:playwright, :test, previous) end)
  end

  defp write_snapshot(snapshots, name, content) do
    path = Path.join(snapshots, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
    path
  end

  defp output_path(name), do: Path.join(Playwright.Test.info().output_dir, name)

  # The test's errors so far (a written snapshot's), their messages.
  defp take_error_messages,
    do: for({_kind, error, _stack} <- TestInfo.take_errors(self()), do: Exception.message(error))

  # playwright-test-fixtures.ts `createImage`, `createWhiteImage`, `paintBlackPixels` and
  # `createWebpImage`, on the driver's pngjs and WebP encoder.
  @image_js """
  const [kind, ...numbers] = args;
  const [width, height, r, g, b, black] = numbers.map(Number);
  const { PNG } = require(utilsBundle);
  const image = new PNG({ width, height });
  for (let i = 0; i < width * height; ++i) {
    image.data[i * 4 + 0] = r;
    image.data[i * 4 + 1] = g;
    image.data[i * 4 + 2] = b;
    image.data[i * 4 + 3] = 255;
  }
  for (let i = 0; i < black; ++i) {
    for (let j = 0; j < 3; ++j)
      image.data[i * 4 + j] = 0;
  }
  const buffer = kind === 'webp' ? utils.encodeWebp({ width, height, data: image.data }, { lossless: true }) : PNG.sync.write(image);
  out(buffer.toString('base64'));
  """

  defp create_image(kind, width, height, {r, g, b}, black \\ 0),
    do: Base.decode64!(Comparators.eval!(@image_js, [kind, width, height, r, g, b, black]))

  test "should support golden", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "snapshot.txt")
  end

  test "should match text snapshot with trailing newline difference", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot1.txt", "Hello world\n")
    write_snapshot(snapshots, "snapshot2.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "snapshot1.txt")
    assert :ok = Expect.to_match_snapshot("Hello world\n", name: "snapshot2.txt")
  end

  test "should work with non-txt extensions", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.csv", "1,2,3")
    assert {:error, %ExpectError{} = error} = Expect.to_match_snapshot("1,2,4", name: "snapshot.csv")
    # deviation: no colors (Playwright.Matchers.MatcherUtils).
    assert Exception.message(error) =~ "-1,2,3"
    assert Exception.message(error) =~ "+1,2,4"
  end

  test "should generate default name", %{snapshots: snapshots} do
    jpeg =
      Base.decode64!(
        "/9j/4AAQSkZJRgABJD+3EOqoh+DYbgljkJTDA0AfvKeYZU/uxcluvipXU7hAGOoguGFv/Tq3/azTyFRJjgsQRp4mu0elkP9IxBh6uj5gpJVpNk9XJdE+51Nk7kUSQSZtPiXYUR2zd7JxzAVMvGFsjQ=="
      )

    # deviation: PNG and JPEG literals in place of `page.screenshot()`, as no comparison runs.
    assert :ok = "foo" |> Expect.soft() |> Expect.to_match_snapshot()
    assert :ok = "bar" |> Expect.soft() |> Expect.to_match_snapshot()
    assert :ok = {:binary, @png} |> Expect.soft() |> Expect.to_match_snapshot()
    assert :ok = {:binary, jpeg} |> Expect.soft() |> Expect.to_match_snapshot()
    assert :ok = {:binary, <<1, 2, 3, 4>>} |> Expect.soft() |> Expect.to_match_snapshot()
    assert length(take_error_messages()) == 5

    for {index, ext} <- [{1, "txt"}, {2, "txt"}, {3, "png"}, {4, "jpg"}, {5, "dat"}] do
      assert File.exists?(output_path("should-generate-default-name-#{index}-actual.#{ext}"))
      assert File.exists?(Path.join(snapshots, "should-generate-default-name-#{index}.#{ext}"))
    end
  end

  test "should generate separate actual results for repeating names", %{snapshots: snapshots} do
    foo = write_snapshot(snapshots, "foo.txt", "b")
    baz = write_snapshot(snapshots, "bar/baz.txt", "c")

    assert :ok = "a" |> Expect.soft() |> Expect.to_match_snapshot(name: "foo.txt")
    assert :ok = "a" |> Expect.soft() |> Expect.to_match_snapshot(name: "foo.txt")
    assert :ok = "b" |> Expect.soft() |> Expect.to_match_snapshot(name: ["bar", "baz.txt"])
    assert :ok = "b" |> Expect.soft() |> Expect.to_match_snapshot(name: ["bar", "baz.txt"])
    assert length(TestInfo.take_errors(self())) == 4

    assert TestInfo.attachments(self()) == [
             %{name: "foo-expected.txt", contentType: "text/plain", path: foo},
             %{name: "foo-actual.txt", contentType: "text/plain", path: output_path("foo-actual.txt")},
             %{name: "foo-1-expected.txt", contentType: "text/plain", path: foo},
             %{name: "foo-1-actual.txt", contentType: "text/plain", path: output_path("foo-1-actual.txt")},
             %{name: "bar/baz-expected.txt", contentType: "text/plain", path: baz},
             %{name: "bar/baz-actual.txt", contentType: "text/plain", path: output_path("bar/baz-actual.txt")},
             %{name: "bar/baz-1-expected.txt", contentType: "text/plain", path: baz},
             %{name: "bar/baz-1-actual.txt", contentType: "text/plain", path: output_path("bar/baz-1-actual.txt")}
           ]
  end

  test "should not attach a missing expected snapshot when update-snapshots is none" do
    put_config(update_snapshots: :none)
    assert {:error, %ExpectError{}} = Expect.to_match_snapshot("a", name: "foo.txt")
    names = Enum.map(TestInfo.attachments(self()), & &1.name)
    assert "foo-actual.txt" in names
    refute "foo-expected.txt" in names
  end

  test "should fail on wrong golden", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.txt", "Line1\nLine2\nLine3\nHello world line1\nLine5\nLine6\nLine7")
    data = ["Line1", "Line22", "Line3", "Hi world line2", "Line5", "Line6", "Line7"]

    assert {:error, error} = Expect.to_match_snapshot(Enum.join(data, "\n"), name: "snapshot.txt")
    output = Exception.message(error)
    assert output =~ "Line1"
    assert output =~ "-Line2"
    assert output =~ "+Line22"
    assert output =~ "Line3"
    assert output =~ "Line5"
    assert output =~ "Line7"
  end

  test "should write detailed failure result to an output folder", %{snapshots: snapshots} do
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")

    assert {:error, %ExpectError{matcherResult: result} = error} =
             Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt")

    assert Exception.message(error) =~ "expect(string).toMatchSnapshot(expected)"
    # The reporter's `Expected:` and `Received:` lines are the result's paths.
    assert result.expected == path
    assert result.actual == output_path("snapshot-actual.txt")
    assert File.exists?(output_path("snapshot-expected.txt"))
    assert File.exists?(output_path("snapshot-actual.txt"))
  end

  test "doesn't create comparison artifacts in an output folder for passed negated snapshot matcher",
       %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert :ok = Expect.not_to_match_snapshot("Hello world updated", name: "snapshot.txt")
    refute File.exists?(output_path("snapshot-expected.txt"))
    refute File.exists?(output_path("snapshot-actual.txt"))
  end

  test "should fail on same snapshots with negate matcher", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert {:error, error} = Expect.not_to_match_snapshot("Hello world", name: "snapshot.txt")
    assert Exception.message(error) =~ "Snapshot comparison failed:"
    assert Exception.message(error) =~ "Expected result should be different from the actual one."
  end

  test "should write missing expectations locally twice and continue", %{snapshots: snapshots} do
    assert :ok = Expect.to_match_snapshot("Hello world", name: "snapshot.txt")
    assert :ok = Expect.to_match_snapshot("Hello world2", name: "snapshot2.txt")

    snapshot1 = Path.join(snapshots, "snapshot.txt")
    snapshot2 = Path.join(snapshots, "snapshot2.txt")

    assert take_error_messages() == [
             "A snapshot doesn't exist at #{snapshot1}, writing actual.",
             "A snapshot doesn't exist at #{snapshot2}, writing actual."
           ]

    assert File.read!(snapshot1) == "Hello world"
    assert File.read!(snapshot2) == "Hello world2"
  end

  test "should not write missing expectations for negated matcher", %{snapshots: snapshots} do
    path = Path.join(snapshots, "snapshot.txt")
    assert {:error, error} = Expect.not_to_match_snapshot("Hello world", name: "snapshot.txt")

    assert Exception.message(error) =~
             ~s(A snapshot doesn't exist at #{path}, matchers using ".not" won't write them automatically.)

    refute File.exists?(path)
  end

  test "should update snapshot with the update-snapshots flag", %{snapshots: snapshots} do
    # `--update-snapshots` alone is `changed`.
    put_config(update_snapshots: :changed)
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")

    output = capture_io(fn -> assert :ok = Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt") end)

    assert output =~ "#{path} does not match, writing actual."
    assert File.read!(path) == "Hello world updated"
  end

  for update_snapshots <- ~w(all changed missing none default) do
    test "should update snapshot with the update-snapshots=#{update_snapshots} (config)", %{snapshots: snapshots} do
      update_snapshots = unquote(update_snapshots)
      put_config(update_snapshots: String.to_atom(update_snapshots))
      path = write_snapshot(snapshots, "snapshot.txt", "Hello world")

      {result, output} =
        with_io(fn -> Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt") end)

      if update_snapshots in ["all", "changed"] do
        assert result == :ok

        if update_snapshots == "all", do: assert(output =~ "#{path} is not the same, writing actual.")
        if update_snapshots == "changed", do: assert(output =~ "#{path} does not match, writing actual.")
        assert File.read!(path) == "Hello world updated"
      else
        assert {:error, error} = result
        assert Exception.message(error) =~ "toMatchSnapshot"
      end
    end
  end

  test "should ignore text snapshot with the ignore-snapshots flag", %{snapshots: snapshots} do
    put_config(ignore_snapshots: true)
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt")
    assert File.read!(path) == "Hello world"
  end

  test "shouldn't update snapshot with the update-snapshots flag for negated matcher", %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert :ok = Expect.not_to_match_snapshot("Hello world updated", name: "snapshot.txt")
    assert File.read!(path) == "Hello world"
  end

  test "should silently write missing expectations locally with the update-snapshots flag", %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)
    path = Path.join(snapshots, "snapshot.txt")
    output = capture_io(fn -> assert :ok = Expect.to_match_snapshot("Hello world new", name: "snapshot.txt") end)
    assert output =~ "A snapshot doesn't exist at #{path}, writing actual"
    assert File.read!(path) == "Hello world new"
    assert TestInfo.take_errors(self()) == []
  end

  test "should pass when writing missing expectations with the update-snapshots=missing flag",
       %{snapshots: snapshots} do
    put_config(update_snapshots: :missing)
    path = Path.join(snapshots, "snapshot.txt")
    output = capture_io(fn -> assert :ok = Expect.to_match_snapshot("Hello world new", name: "snapshot.txt") end)
    assert output =~ "A snapshot doesn't exist at #{path}, writing actual"
    assert File.read!(path) == "Hello world new"
    assert TestInfo.take_errors(self()) == []
  end

  test "should fail when writing missing expectations with the update-snapshots=default flag",
       %{snapshots: snapshots} do
    put_config(update_snapshots: :default)
    path = Path.join(snapshots, "snapshot.txt")
    assert :ok = Expect.to_match_snapshot("Hello world new", name: "snapshot.txt")
    assert take_error_messages() == ["A snapshot doesn't exist at #{path}, writing actual."]
    assert File.read!(path) == "Hello world new"
  end

  test "should still fail on a mismatching expectation with the update-snapshots=missing flag",
       %{snapshots: snapshots} do
    put_config(update_snapshots: :missing)
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")
    assert {:error, %ExpectError{}} = Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt")
    assert File.read!(path) == "Hello world"
  end

  test "should silently write missing expectations locally with the update-snapshots flag for negated matcher",
       %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)
    path = Path.join(snapshots, "snapshot.txt")
    assert {:error, error} = Expect.not_to_match_snapshot("Hello world", name: "snapshot.txt")

    assert Exception.message(error) =~
             ~s(A snapshot doesn't exist at #{path}, matchers using ".not" won't write them automatically.)

    refute File.exists?(path)
  end

  test "should match multiple snapshots", %{snapshots: snapshots} do
    for n <- 1..3, do: write_snapshot(snapshots, "snapshot#{n}.txt", "Snapshot#{n}")
    for n <- 1..3, do: assert(:ok = Expect.to_match_snapshot("Snapshot#{n}", name: "snapshot#{n}.txt"))
  end

  test "should use provided name via options", %{snapshots: snapshots} do
    write_snapshot(snapshots, "provided.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "provided.txt")
  end

  test "should compare binary", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.dat", <<1, 2, 3, 4>>)
    assert :ok = Expect.to_match_snapshot({:binary, <<1, 2, 3, 4>>}, name: "snapshot.dat")
  end

  test "should respect maxDiffPixels option", %{snapshots: snapshots} do
    image1 = create_image("png", 20, 20, {255, 255, 255})
    image2 = create_image("png", 20, 20, {255, 255, 255}, 120)
    write_snapshot(snapshots, "snapshot.png", image1)

    # make sure default comparison fails
    assert {:error, error} = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png")
    assert Exception.message(error) =~ "120 pixels"
    assert Exception.message(error) =~ "ratio 0.30"

    # make sure maxDiffPixels option is respected
    assert :ok = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png", max_diff_pixels: 120)

    # make sure maxDiffPixels option in project config is respected
    put_config(expect: [to_match_snapshot: [max_diff_pixels: 120]])
    assert :ok = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png")
  end

  test "should respect maxDiffPixelRatio option", %{snapshots: snapshots} do
    image1 = create_image("png", 20, 20, {255, 255, 255})
    image2 = create_image("png", 20, 20, {255, 255, 255}, floor(20 * 20 * 0.25))
    write_snapshot(snapshots, "snapshot.png", image1)

    assert {:error, _} = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png")
    assert :ok = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png", max_diff_pixel_ratio: 0.25)

    put_config(expect: [to_match_snapshot: [max_diff_pixel_ratio: 0.25]])
    assert :ok = Expect.to_match_snapshot({:binary, image2}, name: "snapshot.png")
  end

  test "should compare PNG images", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.png", @png)
    assert :ok = Expect.to_match_snapshot({:binary, @png}, name: "snapshot.png")
  end

  test "should compare different PNG images", %{snapshots: snapshots} do
    path = write_snapshot(snapshots, "snapshot.png", @png)

    assert {:error, %ExpectError{matcherResult: result} = error} =
             Expect.to_match_snapshot({:binary, @other_png}, name: "snapshot.png")

    assert Exception.message(error) =~ "expect(Buffer).toMatchSnapshot(expected)"
    assert Exception.message(error) =~ "1 pixels (ratio 1.00 of all image pixels) are different."
    assert result.expected == path
    assert result.actual == output_path("snapshot-actual.png")
    assert result.diff == output_path("snapshot-diff.png")

    for name <- ["snapshot-expected.png", "snapshot-actual.png", "snapshot-diff.png"],
        do: assert(File.exists?(output_path(name)))
  end

  test "should compare WEBP images", %{snapshots: snapshots} do
    # deviation: the same image in place of a 1x1 page screenshot, which needs a browser.
    write_snapshot(snapshots, "snapshot.webp", create_image("webp", 1, 1, {255, 255, 255}))
    assert :ok = Expect.to_match_snapshot({:binary, create_image("webp", 1, 1, {255, 255, 255})}, name: "snapshot.webp")
  end

  test "should compare different WEBP images", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot.webp", create_image("webp", 1, 1, {255, 0, 0}))

    assert {:error, error} =
             Expect.to_match_snapshot({:binary, create_image("webp", 1, 1, {0, 0, 255})}, name: "snapshot.webp")

    assert Exception.message(error) =~ "expect(Buffer).toMatchSnapshot(expected)"
    assert Exception.message(error) =~ "1 pixels (ratio 1.00 of all image pixels) are different."

    for name <- ["snapshot-expected.webp", "snapshot-actual.webp", "snapshot-diff.webp"],
        do: assert(File.exists?(output_path(name)))
  end

  test "should use webp extension for anonymous webp snapshots", %{snapshots: snapshots} do
    # deviation: a WebP image in place of a page screenshot, which needs a browser.
    assert :ok = Expect.to_match_snapshot({:binary, create_image("webp", 2, 2, {0, 0, 0})})
    assert length(TestInfo.take_errors(self())) == 1
    name = "should-use-webp-extension-for-anonymous-webp-snapshots-1"
    assert File.exists?(output_path(name <> "-actual.webp"))
    assert File.exists?(Path.join(snapshots, name <> ".webp"))
  end

  test "should correctly handle different JPEG image signatures", %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)

    # One test of upstream's three: the anonymous names count up.
    output =
      capture_io(fn ->
        assert :ok =
                 Expect.to_match_snapshot(
                   {:binary, <<0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0xBC, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00, 0x49>>}
                 )

        assert :ok = Expect.to_match_snapshot({:binary, @png})

        assert :ok =
                 Expect.to_match_snapshot(
                   {:binary,
                    Base.decode64!(
                      "/9j/4AAQSkZJRgABJD+3EOqoh+DYbgljkJTDA0AfvKeYZU/uxcluvipXU7hAGOoguGFv/Tq3/azTyFRJjgsQRp4mu0elkP9IxBh6uj5gpJVpNk9XJdE+51Nk7kUSQSZtPiXYUR2zd7JxzAVMvGFsjQ=="
                    )}
                 )
      end)

    name = "should-correctly-handle-different-JPEG-image-signatures"

    for file <- ["#{name}-1.jpg", "#{name}-2.png", "#{name}-3.jpg"],
        do: assert(output =~ "A snapshot doesn't exist at #{Path.join(snapshots, file)}, writing actual")
  end

  test "should respect threshold", %{snapshots: snapshots} do
    # deviation: a gray image against a white one, as upstream's canvas assets are not in the release.
    expected = create_image("png", 4, 4, {255, 255, 255})
    actual = {:binary, create_image("png", 4, 4, {180, 180, 180})}
    write_snapshot(snapshots, "snapshot.png", expected)
    write_snapshot(snapshots, "snapshot2.png", expected)

    assert :ok = Expect.to_match_snapshot(actual, name: "snapshot.png", threshold: 0.3)
    assert :ok = Expect.not_to_match_snapshot(actual, name: "snapshot.png", threshold: 0.2)
    assert :ok = Expect.to_match_snapshot(actual, name: "snapshot2.png", threshold: 0.3)
  end

  test "should respect project threshold", %{snapshots: snapshots} do
    put_config(expect: [to_match_snapshot: [threshold: 0.2]])
    expected = create_image("png", 4, 4, {255, 255, 255})
    actual = {:binary, create_image("png", 4, 4, {180, 180, 180})}
    write_snapshot(snapshots, "snapshot.png", expected)

    assert :ok = Expect.to_match_snapshot(actual, name: "snapshot.png", threshold: 0.3)
    assert :ok = Expect.not_to_match_snapshot(actual, name: "snapshot.png")
  end

  test "should sanitize snapshot name when passed as string", %{snapshots: snapshots} do
    write_snapshot(snapshots, "-snapshot-.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "../../snapshot!.txt")
  end

  test "should write missing expectations with sanitized snapshot name", %{snapshots: snapshots} do
    path = Path.join(snapshots, "-snapshot-.txt")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "../../snapshot!.txt")
    assert take_error_messages() == ["A snapshot doesn't exist at #{path}, writing actual."]
    assert File.read!(path) == "Hello world"
  end

  test "should join array of snapshot path segments without sanitizing", %{snapshots: snapshots} do
    write_snapshot(snapshots, "test/path/snapshot.txt", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: ["test", "path", "snapshot.txt"])
  end

  test "should update snapshot with array of path segments", %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)
    path = Path.join(snapshots, "test/path/snapshot.txt")

    output =
      capture_io(fn -> assert :ok = Expect.to_match_snapshot("Hello world", name: ["test", "path", "snapshot.txt"]) end)

    assert output =~ "A snapshot doesn't exist at #{path}, writing actual"
    assert File.read!(path) == "Hello world"
  end

  test "should attach expected/actual/diff with snapshot path", %{snapshots: snapshots} do
    path = write_snapshot(snapshots, "test/path/snapshot.png", @png)
    assert {:error, _} = Expect.to_match_snapshot({:binary, @other_png}, name: ["test", "path", "snapshot.png"])

    assert TestInfo.attachments(self()) == [
             %{name: "test/path/snapshot-expected.png", contentType: "image/png", path: path},
             %{
               name: "test/path/snapshot-actual.png",
               contentType: "image/png",
               path: output_path("test/path/snapshot-actual.png")
             },
             %{
               name: "test/path/snapshot-diff.png",
               contentType: "image/png",
               path: output_path("test/path/snapshot-diff.png")
             }
           ]
  end

  test "should attach expected/actual/diff", %{snapshots: snapshots} do
    path = write_snapshot(snapshots, "snapshot.png", @png)
    assert {:error, _} = Expect.to_match_snapshot({:binary, @other_png}, name: "snapshot.png")

    assert TestInfo.attachments(self()) == [
             %{name: "snapshot-expected.png", contentType: "image/png", path: path},
             %{name: "snapshot-actual.png", contentType: "image/png", path: output_path("snapshot-actual.png")},
             %{name: "snapshot-diff.png", contentType: "image/png", path: output_path("snapshot-diff.png")}
           ]
  end

  test "should attach expected/actual/diff for different sizes", %{snapshots: snapshots} do
    path = write_snapshot(snapshots, "snapshot.png", @png_2x2)
    assert {:error, error} = Expect.to_match_snapshot({:binary, @other_png}, name: "snapshot.png")
    assert Exception.message(error) =~ "Expected an image 2px by 2px, received 1px by 1px."
    assert Exception.message(error) =~ "4 pixels (ratio 1.00 of all image pixels) are different."

    assert TestInfo.attachments(self()) == [
             %{name: "snapshot-expected.png", contentType: "image/png", path: path},
             %{name: "snapshot-actual.png", contentType: "image/png", path: output_path("snapshot-actual.png")},
             %{name: "snapshot-diff.png", contentType: "image/png", path: output_path("snapshot-diff.png")}
           ]
  end

  test "should allow comparing text with text without file extension", %{snapshots: snapshots} do
    write_snapshot(snapshots, "snapshot-no-extension", "Hello world")
    assert :ok = Expect.to_match_snapshot("Hello world", name: "snapshot-no-extension")
  end

  test "should throw if a Promise was passed to toMatchSnapshot" do
    promise = Playwright.Promise.async(fn -> :ok end)

    assert {:error, %RuntimeError{message: message}} = Expect.to_match_snapshot(promise, name: "foobar")

    assert message =~
             "An unresolved Promise was passed to toMatchSnapshot(), make sure to resolve it by adding await to it."
  end

  test "should respect update snapshot option from config", %{snapshots: snapshots} do
    put_config(update_snapshots: :changed)
    path = write_snapshot(snapshots, "snapshot.txt", "Hello world")
    output = capture_io(fn -> assert :ok = Expect.to_match_snapshot("Hello world updated", name: "snapshot.txt") end)
    assert output =~ "#{path} does not match, writing actual."
    assert File.read!(path) == "Hello world updated"
  end

  describe "Elixir" do
    test "a plain binary is a string: compared as text, or rejected by an image snapshot", %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.png", @png)
      assert {:error, error} = Expect.to_match_snapshot(@png, name: "snapshot.png")
      assert Exception.message(error) =~ "expect(string).toMatchSnapshot(expected)"
      assert Exception.message(error) =~ "Actual result should be a Buffer."
    end

    test "the bang form raises the ExpectError", %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.txt", "Hello world")
      assert :ok = Expect.to_match_snapshot!("Hello world", name: "snapshot.txt")
      assert_raise ExpectError, ~r/toMatchSnapshot/, fn -> Expect.to_match_snapshot!("Bye", name: "snapshot.txt") end
    end

    test "an invalid expected image raises upstream's error", %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.png", "not a png")

      assert {:error, %RuntimeError{message: "Could not decode expected image as PNG."}} =
               Expect.to_match_snapshot({:binary, @png}, name: "snapshot.png")
    end

    test "the option checks of the helper", %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.png", @png)

      assert {:error, %RuntimeError{message: "`maxDiffPixels` option value must be non-negative integer"}} =
               Expect.to_match_snapshot({:binary, @png}, name: "snapshot.png", max_diff_pixels: -1)

      assert {:error, %RuntimeError{message: "`maxDiffPixelRatio` option value must be between 0 and 1"}} =
               Expect.to_match_snapshot({:binary, @png}, name: "snapshot.png", max_diff_pixel_ratio: 2)

      assert_raise ArgumentError, ~r/unknown option/, fn ->
        Playwright.Matchers.Expect.app_env_expect_config(expect: [to_match_snapshot: [timeout: 1]])
      end
    end

    test "a string is compared as text whatever the extension, a Buffer byte by byte", %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.dat", "a\n")
      assert :ok = Expect.to_match_snapshot("a", name: "snapshot.dat")
      assert {:error, error} = Expect.to_match_snapshot({:binary, "a"}, name: "snapshot.dat")
      assert Exception.message(error) =~ "Buffers differ"
    end

    test "a text snapshot is decoded as upstream's toString('utf-8'): invalid bytes are U+FFFD",
         %{snapshots: snapshots} do
      write_snapshot(snapshots, "snapshot.txt", <<0xFF>>)
      assert :ok = Expect.to_match_snapshot("\uFFFD", name: "snapshot.txt")
    end

    test "a relative cache_dir of the driver", %{snapshots: snapshots, tmp_dir: tmp_dir} do
      previous = Application.get_env(:playwright, :driver, [])
      # Relative without a leading `../`, which Node's `require` would take for a package name.
      link = Path.join(tmp_dir, "cache")
      File.ln_s!(Playwright.Driver.cache_dir(), link)
      cache_dir = Path.relative_to_cwd(link)
      refute String.starts_with?(cache_dir, ".")
      Application.put_env(:playwright, :driver, Keyword.put(previous, :cache_dir, cache_dir))
      on_exit(fn -> Application.put_env(:playwright, :driver, previous) end)
      assert Path.type(cache_dir) == :relative

      write_snapshot(snapshots, "snapshot.txt", "a")
      assert {:error, error} = Expect.to_match_snapshot("b", name: "snapshot.txt")
      assert Exception.message(error) =~ "+b"
    end

    test "the name or the path, not both; outside a test, the path", %{tmp_dir: tmp_dir} do
      assert {:error, error} = Expect.to_match_snapshot("a", name: "a.txt", path: "a.txt")
      assert Exception.message(error) =~ "not both"

      path = Path.join(tmp_dir, "outside.txt")

      Task.async(fn ->
        Process.delete(:"$callers")

        assert {:error, %RuntimeError{message: "toMatchSnapshot() requires the path option"}} =
                 Expect.to_match_snapshot("a", name: "a.txt")

        assert capture_io(fn -> assert :ok = Expect.to_match_snapshot("a", path: path) end) =~ "writing actual"
        assert :ok = Expect.to_match_snapshot("a", path: path)
        assert {:error, %ExpectError{matcherResult: result}} = Expect.to_match_snapshot("b", path: path)
        assert result.actual == Path.join(tmp_dir, "outside-actual.txt")
      end)
      |> Task.await(:infinity)

      assert File.read!(path) == "a"
    end
  end
end
