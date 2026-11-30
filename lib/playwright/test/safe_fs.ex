defmodule Playwright.Test.SafeFs do
  @moduledoc false
  # Elixir only: the filesystem safety of the reporters (`Playwright.Test.HTMLFormatter`,
  # `Playwright.Test.BlobFormatter`, `Playwright.Test.MergeReports`, `Playwright.Test.ReportServer`):
  #
  #   * `inside?/2` - upstream's `isRealPathInside` (`packages/utils/fileUtils.ts`), containment with
  #     symlinks resolved, for what is read or served (`serveFile`'s check, `packages/utils/httpServer.ts`).
  #   * `clear_folder!/1` - upstream's `removeFolders([dir])`, which removes whatever it is given:
  #     here never a filesystem root, the home directory, the working directory or a folder that
  #     holds it. A symlink is removed, not its target, so the check is on the path as removed
  #     (`removal_path/1`: its parent's symlinks resolved, not its own).
  #   * `validate_entry_name!/1`, `destination!/2`, `extract_zip!/2` - a zip's entries extracted under
  #     a folder, as upstream's `extractZip` (`packages/utils/third_party/extractZip.ts`) with yauzl's
  #     `validateFileName`: no absolute name, backslash or `..` segment, and each entry's folder,
  #     its symlinks resolved, inside the target. OTP's `:zip` writes a symlink entry as a regular
  #     file (its target's path as content), so an entry never creates a symlink to escape by.

  @doc """
  `realPathOrSelf`: `path` expanded, its symlinks resolved; a part that doesn't exist is kept as is
  (`fs.realpathSync` of the parent, then the rest).
  """
  def canonical(path, depth \\ 0) do
    [root | parts] = Path.split(Path.expand(path))
    Enum.reduce(parts, root, fn part, resolved -> resolve_link(Path.join(resolved, part), depth) end)
  end

  defp resolve_link(path, depth) when depth < 40 do
    case :file.read_link(String.to_charlist(path)) do
      {:ok, target} -> canonical(Path.expand(to_string(target), Path.dirname(path)), depth + 1)
      {:error, _not_a_link} -> path
    end
  end

  defp resolve_link(path, _depth), do: path

  @doc "`isRealPathInside(root, candidate)`: `candidate` is `root` or below it, symlinks resolved."
  def inside?(root, candidate), do: path_inside?(canonical(root), canonical(candidate))

  # `isPathInside` of two resolved paths.
  defp path_inside?(root, candidate),
    do: candidate == root or filesystem_root?(root) or String.starts_with?(candidate, root <> "/")

  @doc "Whether `dir` (expanded) is a filesystem root: `/`, a Windows volume's (`C:/`, `C:\\`)."
  def filesystem_root?(dir), do: Path.dirname(dir) == dir or dir =~ ~r{\A[A-Za-z]:[/\\]?\z}

  @doc """
  The path `File.rm_rf/1` of `dir` removes, symlinks resolved but the last part's: a symlink is
  removed itself, not its target.
  """
  def removal_path(dir) do
    dir = Path.expand(dir)
    if filesystem_root?(dir), do: dir, else: Path.join(canonical(Path.dirname(dir)), Path.basename(dir))
  end

  @doc """
  Removes the folder `dir` (expanded; a symlink itself), as upstream's `removeFolders([dir])`, but
  raises `ArgumentError` for a filesystem root, the home directory, the working directory or a
  folder that holds it (`removal_path/1` compared with their real paths).
  """
  def clear_folder!(dir) do
    removed = removal_path(dir)
    cwd = canonical(File.cwd!())
    home = System.user_home() && canonical(System.user_home())

    cond do
      filesystem_root?(removed) -> refuse(removed, "a filesystem root")
      removed == home -> refuse(removed, "the home directory")
      removed == cwd -> refuse(removed, "the working directory")
      path_inside?(removed, cwd) -> refuse(removed, "a parent of the working directory")
      true -> File.rm_rf!(Path.expand(dir))
    end
  end

  defp refuse(dir, what), do: raise(ArgumentError, "refusing to clear #{inspect(dir)} for a report: it is #{what}")

  @doc """
  yauzl's `validateFileName` of a zip entry's name: raises for a backslash, an absolute name or a
  `..` segment, else returns the name.
  """
  def validate_entry_name!(name) do
    cond do
      String.contains?(name, "\\") -> raise "invalid characters in fileName: " <> name
      name =~ ~r/^[a-zA-Z]:/ or String.starts_with?(name, "/") -> raise "absolute path: " <> name
      ".." in String.split(name, "/") -> raise "invalid relative path: " <> name
      true -> name
    end
  end

  @doc """
  Where the zip entry `name` goes under `root`: its name validated (`validate_entry_name!/1`) and
  its folder, symlinks resolved, inside `root` (`extractZip`'s "Out of bound path"), else raises.
  """
  def destination!(root, name) do
    dest = Path.join(root, validate_entry_name!(name))

    if !inside?(root, Path.dirname(dest)),
      do: raise(~s(Out of bound path "#{canonical(Path.dirname(dest))}" found while processing file #{name}))

    dest
  end

  @doc """
  Extracts the zip `zip` into the folder `dir`, every entry checked first (`destination!/2`):
  `{:ok, paths}`, or raises before anything is written.
  """
  def extract_zip!(zip, dir) do
    case :zip.list_dir(String.to_charlist(zip)) do
      {:ok, listing} ->
        for {:zip_file, name, _info, _comment, _offset, _size} <- listing, do: destination!(dir, to_string(name))
        :zip.unzip(String.to_charlist(zip), cwd: String.to_charlist(dir))

      error ->
        error
    end
  end
end
