defmodule Playwright.Test.SafeFsTest do
  # `Playwright.Test.SafeFs`, the reporters' filesystem safety: the folder a report clears, the
  # files a report server serves, and the entries of an extracted zip, with symlinks to allowed
  # and disallowed targets.
  use ExUnit.Case, async: true

  alias Playwright.Test.SafeFs

  @moduletag :tmp_dir

  # Elixir only: a report folder is never a filesystem root, the home directory, the working
  # directory or a parent of it, however it's given (upstream clears an `outputFolder: '.'`).
  test "clear_folder! refuses a root, the home directory, the working directory and its parents", %{tmp_dir: tmp_dir} do
    cwd = File.cwd!()

    for dir <- ["", ".", "..", cwd, Path.dirname(cwd), "/", System.user_home!(), "~"] do
      assert_raise ArgumentError, ~r/refusing to clear/, fn -> SafeFs.clear_folder!(dir) end
    end

    # Every filesystem root, also a Windows volume's (the predicate: `Path` on POSIX has no volumes).
    for root <- ["/", "C:/", "c:\\", "D:"], do: assert(SafeFs.filesystem_root?(root), root)
    refute SafeFs.filesystem_root?("C:/report")

    # The working directory reached through a symlinked parent (`$PWD` on macOS: `/tmp` for
    # `/private/tmp`).
    parent_link = Path.join(tmp_dir, "parent-link")
    File.ln_s!(Path.dirname(cwd), parent_link)

    assert_raise ArgumentError, ~r/the working directory/, fn ->
      SafeFs.clear_folder!(Path.join(parent_link, Path.basename(cwd)))
    end

    assert File.dir?(cwd)

    report = Path.join(tmp_dir, "playwright-report")
    File.mkdir_p!(Path.join(report, "data"))
    SafeFs.clear_folder!(report)
    refute File.exists?(report)
  end

  # A report folder that is a symlink: the link is removed, not its target (upstream's `fs.rm`), so
  # a link to the working directory or to any other folder leaves that folder alone.
  test "clear_folder! of a symlink removes the link, not its target", %{tmp_dir: tmp_dir} do
    important = Path.join(tmp_dir, "important")
    File.mkdir_p!(important)
    File.write!(Path.join(important, "keep.txt"), "keep")

    for {name, target} <- [{"playwright-report", important}, {"cwd-link", File.cwd!()}] do
      link = Path.join(tmp_dir, name)
      File.ln_s!(target, link)
      SafeFs.clear_folder!(link)
      assert {:error, :enoent} = File.lstat(link)
    end

    assert File.read!(Path.join(important, "keep.txt")) == "keep"
    assert File.dir?(File.cwd!())
  end

  # `isRealPathInside`: symlinks resolved, a missing tail compared as is.
  test "inside? resolves symlinks: a link out of the root is outside, one within it inside", %{tmp_dir: tmp_dir} do
    root = Path.join(tmp_dir, "root")
    outside = Path.join(tmp_dir, "outside")
    File.mkdir_p!(Path.join(root, "data"))
    File.mkdir_p!(outside)
    File.ln_s!(outside, Path.join(root, "escape"))
    File.ln_s!(Path.join(root, "data"), Path.join(root, "alias"))

    assert SafeFs.inside?(root, Path.join(root, "data/a.png"))
    assert SafeFs.inside?(root, Path.join(root, "alias/a.png"))
    assert SafeFs.inside?(root, Path.join(root, "missing/a.png"))
    refute SafeFs.inside?(root, Path.join(root, "escape/secret"))
    refute SafeFs.inside?(root, Path.join(root, "../outside"))
    refute SafeFs.inside?(root, tmp_dir)
  end

  # yauzl's `validateFileName` and `extractZip`'s "Out of bound path": the entry's folder, through
  # a symlink already in the target, stays inside it.
  test "an entry name is validated, and its folder stays inside the target", %{tmp_dir: tmp_dir} do
    for {name, message} <- [
          {"/etc/passwd", "absolute path"},
          {"C:/x", "absolute path"},
          {"a/../../x", "invalid relative path"},
          {"..", "invalid relative path"},
          {"a\\b", "invalid characters"}
        ] do
      assert_raise RuntimeError, ~r/#{message}/, fn -> SafeFs.destination!(tmp_dir, name) end
    end

    assert SafeFs.destination!(tmp_dir, "resources/a.png") == Path.join(tmp_dir, "resources/a.png")

    outside = Path.join(tmp_dir, "outside")
    target = Path.join(tmp_dir, "target")
    File.mkdir_p!(outside)
    File.mkdir_p!(target)
    File.ln_s!(outside, Path.join(target, "resources"))
    assert_raise RuntimeError, ~r/Out of bound path/, fn -> SafeFs.destination!(target, "resources/a.png") end
  end

  # A zip with an entry out of the target: nothing is written.
  test "extract_zip! checks every entry before it writes", %{tmp_dir: tmp_dir} do
    zip = Path.join(tmp_dir, "report.zip")
    target = Path.join(tmp_dir, "target")
    File.mkdir_p!(target)

    {:ok, _} =
      :zip.create(String.to_charlist(zip), [{~c"index.html", "<html></html>"}, {~c"a/../../evil.txt", "evil"}])

    assert_raise RuntimeError, "invalid relative path: a/../../evil.txt", fn -> SafeFs.extract_zip!(zip, target) end
    assert File.ls!(target) == []
    refute File.exists?(Path.join(tmp_dir, "evil.txt"))

    {:ok, _} = :zip.create(String.to_charlist(zip), [{~c"index.html", "<html></html>"}, {~c"data/a.txt", "a"}])
    assert {:ok, _files} = SafeFs.extract_zip!(zip, target)
    assert File.read!(Path.join(target, "data/a.txt")) == "a"
  end
end
