defmodule Playwright.Runtime.PrivateTmpDir do
  @moduledoc false
  # Elixir only: a new directory that only this user can read, for temporary files that may hold
  # private data (the comparators' inputs, codegen's recording). An unpredictable name, created
  # exclusively (an existing one, which another user could have planted, is never reused), as
  # Node's `fs.mkdtemp`, with mode 0700. The BEAM has no per-call umask, so the mode is set after
  # the create: a directory that is not empty once it is private had an entry planted in between,
  # and is removed for a fresh one. Write its files with `[:exclusive]`.

  @doc false
  def create!(prefix, parent \\ System.tmp_dir!(), attempts \\ 10) do
    dir = Path.join(parent, prefix <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false))

    case File.mkdir(dir) do
      :ok ->
        File.chmod!(dir, 0o700)

        case File.ls!(dir) do
          [] ->
            dir

          _planted when attempts > 1 ->
            File.rm_rf!(dir)
            create!(prefix, parent, attempts - 1)

          _planted ->
            File.rm_rf!(dir)
            raise File.Error, reason: :eexist, action: "make an empty private directory", path: dir
        end

      {:error, :eexist} when attempts > 1 ->
        create!(prefix, parent, attempts - 1)

      {:error, reason} ->
        raise File.Error, reason: reason, action: "make directory", path: dir
    end
  end
end
