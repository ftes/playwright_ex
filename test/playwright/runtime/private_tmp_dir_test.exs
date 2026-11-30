defmodule Playwright.Runtime.PrivateTmpDirTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Playwright.Runtime.PrivateTmpDir

  @moduletag :tmp_dir

  test "a new directory only this user can read, each time", %{tmp_dir: parent} do
    dir = PrivateTmpDir.create!("x-", parent)
    other = PrivateTmpDir.create!("x-", parent)

    assert Path.dirname(dir) == parent
    assert "x-" <> _ = Path.basename(dir)
    assert dir != other
    assert (File.stat!(dir).mode &&& 0o777) == 0o700
    assert File.ls!(dir) == []
  end

  # How its files are written (`Playwright.Utils.Comparators`): an exclusive open fails on an
  # existing entry, a symlink included, instead of following it.
  test "an exclusive write does not follow a planted symlink", %{tmp_dir: parent} do
    dir = PrivateTmpDir.create!("x-", parent)
    target = Path.join(parent, "target")
    File.write!(target, "original")
    File.ln_s!(target, Path.join(dir, "0"))

    assert_raise File.Error, ~r/file already exists/, fn ->
      File.write!(Path.join(dir, "0"), "overwritten", [:exclusive])
    end

    assert File.read!(target) == "original"
  end

  test "an error when it can't create one", %{tmp_dir: parent} do
    assert_raise File.Error, ~r/could not make directory/, fn ->
      PrivateTmpDir.create!("x-", Path.join(parent, "missing"))
    end
  end
end
