defmodule Playwright.Driver do
  @moduledoc """
  Installs and locates the Playwright driver: a pinned `playwright-core` npm package plus
  the pinned Node.js binary for the host platform. No Node.js is needed beforehand.

  Mirrors playwright-python (`scripts/build_driver.py`, `_impl/_driver.py`), except that
  Python assembles the bundle at wheel-build time and we do it lazily on the user's machine.

  Layout (same as Python's `playwright/driver/`):

      <cache_dir>/<driver_version>/<platform>/
        node | node.exe   Node.js binary (not with `:node`)
        LICENSE           Node.js license (not with `:node`)
        package/          playwright-core npm package (package/cli.js is the entry point)

  `cache_dir` defaults to `:filename.basedir(:user_cache, "playwright")`, overridable with
  the `:cache_dir` option.

  Overrides:

    * `executable: path` - an npm-managed `playwright` CLI (e.g. `node_modules/.bin/playwright`),
      run as `path run-driver`. Nothing is downloaded.
    * `node: path` - like Python: use this Node binary with the cached `package/cli.js`. Only the
      package is downloaded.

  Neither is checked against the pins: the CLI should be npm's `playwright` at `version/0`, and
  the Node binary one that version supports.

  ## Configuration

  The options default to `config :playwright, :driver`, which `Playwright.Supervisor` and
  `mix playwright.install` both read:

      config :playwright, :driver, cache_dir: "/cache"

  Put it in `config/config.exs`, not in a file imported only for one environment (such as
  `config/test.exs`: `mix playwright.install` usually runs in `:dev`) or in `config/runtime.exs`
  (`mix playwright.install` doesn't compile the project, so it doesn't read it). Mix evaluates
  `config/config.exs` on every run, so an environment variable read there takes effect each time,
  locally and in CI. No option has an environment variable: the library reads only those
  upstream's client and reporters read (such as `PWDEBUG`, `PWDEBUGIMPL`, `GITHUB_WORKSPACE`),
  `HTTPS_PROXY` (or `https_proxy`) for the driver download and, on Windows,
  `PROCESSOR_ARCHITECTURE` for its platform; the Playwright CLI reads its own, such as
  `PLAYWRIGHT_BROWSERS_PATH`. To take an option from one of your choice (an empty one counts as
  unset):

      if dir = System.get_env("PLAYWRIGHT_CACHE_DIR") do
        config :playwright, :driver, cache_dir: dir
      end

  A release evaluates `config/config.exs` when it's built, so a release that sets these at boot
  reads them in `config/runtime.exs`, which `Playwright.Supervisor` sees.
  """

  @checksums_file Path.join([__DIR__, "..", "..", "priv", "driver_checksums.exs"])
  @external_resource @checksums_file
  @checksums @checksums_file |> File.read!() |> Code.eval_string() |> elem(0)

  # One line each at the repo root, as playwright-python's DRIVER_VERSION and NODE_VERSION (whose
  # Node version we follow). CI keys caches on them; upstream-check.sh reads DRIVER_VERSION.
  @driver_version_file Path.join([__DIR__, "..", "..", "DRIVER_VERSION"])
  @node_version_file Path.join([__DIR__, "..", "..", "NODE_VERSION"])
  @external_resource @driver_version_file
  @external_resource @node_version_file
  @driver_version @driver_version_file |> File.read!() |> String.trim()
  @node_version @node_version_file |> File.read!() |> String.trim()

  @platforms ~w(darwin-arm64 darwin-x64 linux-x64 linux-arm64 win-x64 win-arm64)

  @typedoc """
  An option, overriding `config :playwright, :driver` (see the module docs). `:platform` (nodejs.org
  naming, `"linux-x64"`) installs or locates the driver of another platform than the host's.
  """
  @type option ::
          {:executable, Path.t()} | {:node, Path.t()} | {:cache_dir, Path.t()} | {:platform, String.t()}

  @doc "The pinned Playwright version (`playwright-core` on npm), which the driver runs."
  @spec version() :: String.t()
  def version, do: @driver_version

  @doc "The pinned Node.js version the driver runs on (unless `:node` or `:executable` is set)."
  @spec node_version() :: String.t()
  def node_version, do: @node_version

  @doc false
  def platforms, do: @platforms
  @doc false
  def checksums, do: @checksums

  @doc """
  The driver command: `{program, args_prefix}`, to which `run-driver`, `install ...` etc. are
  appended. Doesn't install, see `ensure_installed/1`.
  """
  @spec executable([option()]) :: {String.t(), [String.t()]}
  def executable(opts \\ []) do
    cond do
      exe = option(opts, :executable) ->
        {Path.expand(exe), []}

      node = option(opts, :node) ->
        {Path.expand(node), [cli_path(opts)]}

      true ->
        {node_path(opts), [cli_path(opts)]}
    end
  end

  @doc """
  Installs the driver unless it is installed (`install/1`), then returns `executable/1`.
  `Playwright.Supervisor` calls it when it starts.
  """
  @spec ensure_installed([option()]) :: {String.t(), [String.t()]}
  def ensure_installed(opts \\ []) do
    if not installed?(opts), do: install(opts)
    executable(opts)
  end

  @doc """
  Whether what the options need is installed in `install_dir/1`: nothing with `:executable`,
  the package with `:node`, else the package and Node.
  """
  @spec installed?([option()]) :: boolean()
  def installed?(opts \\ []) do
    option(opts, :executable) != nil or complete?(install_dir(opts), opts)
  end

  @doc """
  The `playwright-core` package of the driver (`require.resolve('playwright-core')`'s folder), for
  its apps (`lib/vite/htmlReport`, `lib/vite/traceViewer`): with `:executable`, the one the CLI's
  package resolves (its symlinks followed, then Node's lookup in `node_modules` up from it), else
  the cached `package`.
  """
  @spec core_package_dir([option()]) :: String.t()
  def core_package_dir(opts \\ []) do
    case option(opts, :executable) do
      nil -> Path.join(install_dir(opts), "package")
      exe -> exe |> Path.expand() |> real_path() |> Path.dirname() |> package_root() |> resolve_core()
    end
  end

  defp real_path(path) do
    case :file.read_link_all(String.to_charlist(path)) do
      {:ok, target} -> real_path(Path.expand(to_string(target), Path.dirname(path)))
      {:error, _not_a_link} -> path
    end
  end

  # The folder of the nearest `package.json` at or above `dir`.
  defp package_root(dir) do
    cond do
      File.regular?(Path.join(dir, "package.json")) -> dir
      Path.dirname(dir) == dir -> raise "Playwright.Driver: no package.json above #{dir}"
      true -> package_root(Path.dirname(dir))
    end
  end

  # `require.resolve('playwright-core')` from the package `root`: itself, else the nearest
  # `node_modules/playwright-core` at or above it.
  defp resolve_core(root) do
    if JSON.decode!(File.read!(Path.join(root, "package.json")))["name"] == "playwright-core",
      do: root,
      else: find_core(root, root)
  end

  defp find_core(dir, root) do
    candidate = Path.join([dir, "node_modules", "playwright-core"])

    cond do
      File.regular?(Path.join(candidate, "package.json")) -> candidate
      Path.dirname(dir) == dir -> raise "Playwright.Driver: no playwright-core resolves from #{root}"
      true -> find_core(Path.dirname(dir), root)
    end
  end

  @doc "Where the pinned driver is (or will be) installed: `<cache_dir>/<version>/<platform>`."
  @spec install_dir([option()]) :: String.t()
  def install_dir(opts \\ []), do: Path.join([cache_dir(opts), @driver_version, opts[:platform] || platform!()])

  @doc """
  The cache directory: the `:cache_dir` option (or config), else the user cache
  directory (`:filename.basedir(:user_cache, "playwright")`).
  """
  @spec cache_dir([option()]) :: String.t()
  def cache_dir(opts \\ []) do
    option(opts, :cache_dir) ||
      List.to_string(:filename.basedir(:user_cache, ~c"playwright"))
  end

  @doc """
  Downloads, verifies and extracts what the options need: nothing with `:executable`, only the
  package with `:node`, else the package and Node. Idempotent; atomic (everything happens in a
  temp dir next to the target, which is renamed into place only after all checks passed).

  Options: those of `t:option/0`, `force: true` to reinstall. Raises if a download or a checksum
  fails.
  """
  @spec install([option() | {:force, boolean()}]) :: :ok
  def install(opts \\ []) do
    if option(opts, :executable), do: :ok, else: install_driver(opts)
  end

  defp install_driver(opts) do
    platform = opts[:platform] || platform!()
    platform in @platforms || unsupported!("Playwright.Driver.install/1", platform)
    opts = Keyword.put(opts, :platform, platform)
    target = install_dir(opts)
    force = Keyword.get(opts, :force, false)

    # A directory with a file missing (an interrupted copy, a cleaned cache) is repaired.
    if complete?(target, opts) and not force do
      :ok
    else
      checksums = opts[:checksums] || @checksums
      parent = Path.dirname(target)
      File.mkdir_p!(parent)
      tmp = Path.join(parent, ".tmp-#{platform}-#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp)

      try do
        build(tmp, platform, checksums, !option(opts, :node))

        # A concurrent installer's complete result stays: it is equally valid, and may be running.
        if File.dir?(target) and (force or not complete?(target, opts)), do: File.rm_rf!(target)

        case File.rename(tmp, target) do
          :ok ->
            :ok

          # Lost a race against a concurrent installer.
          {:error, reason} when reason in [:eexist, :enotempty] ->
            :ok

          {:error, reason} ->
            raise "Playwright.Driver.install/1: could not move the driver into #{target}, got: #{inspect(reason)}"
        end
      after
        File.rm_rf(tmp)
      end
    end
  end

  defp complete?(dir, opts) do
    File.regular?(Path.join([dir, "package", "cli.js"])) and
      (option(opts, :node) != nil or File.regular?(Path.join(dir, node_file(Path.basename(dir)))))
  end

  defp build(tmp, platform, checksums, with_node?) do
    downloads = Path.join(tmp, ".downloads")
    File.mkdir_p!(downloads)

    # playwright-core: npm tarball, verified against the npm registry's SRI integrity.
    tgz = Path.join(downloads, "playwright-core.tgz")
    download!(npm_url(), tgz)
    verify!(tgz, checksums.playwright_core)

    :ok =
      :erl_tar.extract(String.to_charlist(tgz), [:compressed, {:cwd, String.to_charlist(tmp)}])

    File.regular?(Path.join([tmp, "package", "cli.js"])) ||
      raise "Playwright.Driver.install/1: package/cli.js missing in #{npm_url()}"

    # Node.js: official archive, verified against SHASUMS256.txt. Only node + LICENSE are kept.
    if with_node? do
      expected = Map.fetch!(checksums.node, platform)
      archive = Path.join(downloads, node_archive(platform))
      download!(node_url(platform), archive)
      verify!(archive, "sha256-hex:" <> expected)
      extract_node!(archive, platform, tmp)
    end

    File.rm_rf!(downloads)
    :ok
  end

  defp extract_node!("" <> archive, "win-" <> _ = platform, tmp) do
    dir = "node-v#{@node_version}-#{platform}"
    files = [~c"#{dir}/node.exe", ~c"#{dir}/LICENSE"]
    {:ok, entries} = :zip.extract(String.to_charlist(archive), [{:file_list, files}, :memory])

    for {name, data} <- entries,
        do: File.write!(Path.join(tmp, Path.basename(List.to_string(name))), data)

    :ok
  end

  defp extract_node!(archive, platform, tmp) do
    dir = "node-v#{@node_version}-#{platform}"
    files = [~c"#{dir}/bin/node", ~c"#{dir}/LICENSE"]

    {:ok, entries} =
      :erl_tar.extract(String.to_charlist(archive), [:compressed, :memory, {:files, files}])

    length(entries) == 2 || raise "Playwright.Driver.install/1: unexpected Node.js archive layout in #{archive}"

    for {name, data} <- entries do
      dest = Path.join(tmp, Path.basename(List.to_string(name)))
      File.write!(dest, data)
      if Path.basename(dest) == "node", do: File.chmod!(dest, 0o755)
    end

    :ok
  end

  @doc """
  Installs browsers with the driver's own Node, like `python -m playwright install ...`
  (which forwards its argv to `node cli.js`). No args installs its default browsers, as
  `npx playwright install`. Browsers land in Playwright's usual
  location (`PLAYWRIGHT_BROWSERS_PATH`, default `~/Library/Caches/ms-playwright` etc). The
  output goes to stdout. Raises if the CLI exits with a non-zero status, as `install/1` raises.
  """
  @spec install_browsers([String.t()], [option()]) :: :ok
  def install_browsers(args \\ [], opts \\ []) do
    case run_cli(["install" | args], opts) do
      0 ->
        :ok

      status ->
        raise "Playwright.Driver.install_browsers/2: playwright install failed, expected exit status 0, got: #{status}"
    end
  end

  @doc false
  # Runs the driver's `playwright` CLI with `args` (installing the driver first if needed), its
  # output to stdout, and returns its exit status. `mix playwright.cli`, `mix playwright.codegen`
  # and `install_browsers/2`. `env:` adds environment variables.
  @spec run_cli([String.t()], [option() | {:env, [{String.t(), String.t()}]}]) :: non_neg_integer()
  def run_cli(args, opts \\ []) do
    {env, opts} = Keyword.pop(opts, :env, [])
    {program, prefix} = ensure_installed(opts)

    {_, status} =
      System.cmd(program, prefix ++ args, env: driver_env() ++ env, into: IO.stream(), stderr_to_stdout: true)

    status
  end

  # PW_LANG_NAME: not "node", and not in the driver's embedder list, so APIRequestContext's
  # default User-Agent ends in "unknown/unknown" (upstream JS: "node/<version>"). (Lone surrogates:
  # `supportsLoneSurrogates` in `Connection.Root.initialize/2`.)
  @doc false
  def driver_env, do: [{"PW_LANG_NAME", "elixir"}, {"PW_CLI_DISPLAY_VERSION", @driver_version}]

  # --- verification -------------------------------------------------------

  @doc false
  # Verifies `path` against `expected`: an npm SRI string (`sha512-<base64>`) or
  # `sha256-hex:<hex>` (nodejs.org SHASUMS256). Raises with a clear message on mismatch.
  def verify!(path, expected) do
    {algo, want} =
      case expected do
        "sha512-" <> b64 -> {:sha512, Base.decode64!(b64)}
        "sha256-hex:" <> hex -> {:sha256, Base.decode16!(hex, case: :mixed)}
      end

    got =
      path
      |> File.stream!(65_536)
      |> Enum.reduce(:crypto.hash_init(algo), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()

    if got != want do
      raise Playwright.Driver.ChecksumError,
        message:
          "Playwright.Driver.verify!/2: checksum mismatch for #{Path.basename(path)} (#{algo}), " <>
            "expected #{Base.encode16(want, case: :lower)}, got: #{Base.encode16(got, case: :lower)}. " <>
            "The download may be corrupted or tampered with. Nothing was installed."
    end

    :ok
  end

  # --- urls / platform ----------------------------------------------------

  @doc false
  def npm_url, do: "https://registry.npmjs.org/playwright-core/-/playwright-core-#{@driver_version}.tgz"

  @doc false
  def node_archive("win-" <> _ = p), do: "node-v#{@node_version}-#{p}.zip"
  def node_archive(p), do: "node-v#{@node_version}-#{p}.tar.gz"
  @doc false
  def node_url(p), do: "https://nodejs.org/dist/v#{@node_version}/#{node_archive(p)}"

  defp node_path(opts) do
    dir = install_dir(opts)
    Path.join(dir, node_file(Path.basename(dir)))
  end

  defp node_file("win-" <> _), do: "node.exe"
  defp node_file(_platform), do: "node"

  defp cli_path(opts), do: Path.join([install_dir(opts), "package", "cli.js"])

  @doc false
  # Host platform in nodejs.org naming, or raises for unsupported hosts.
  def platform! do
    case platform() do
      {:ok, p} -> p
      {:error, desc} -> unsupported!("Playwright.Driver.platform!/0", desc)
    end
  end

  defp unsupported!(label, desc) do
    raise """
    #{label}: no driver download for this platform, expected one of #{Enum.join(@platforms, ", ")}, got: #{desc}.
    Install Playwright yourself (`npm i playwright@#{@driver_version}`) and pass
    `executable: "node_modules/.bin/playwright"` (or `config :playwright, :driver, executable: ...`).\
    """
  end

  @doc false
  def platform do
    arch = :system_architecture |> :erlang.system_info() |> List.to_string()

    {os, cpu} =
      case :os.type() do
        {:win32, _} -> {"win", System.get_env("PROCESSOR_ARCHITECTURE", "")}
        {:unix, :darwin} -> {"darwin", arch}
        {:unix, :linux} -> {"linux", arch}
        {:unix, other} -> {Atom.to_string(other), arch}
      end

    cpu =
      cond do
        cpu =~ ~r/^(x86_64|amd64)/i -> "x64"
        cpu =~ ~r/^(aarch64|arm64)/i -> "arm64"
        true -> cpu
      end

    p = "#{os}-#{cpu}"

    cond do
      # Official Node.js builds are glibc-only (no Alpine/musl), like Playwright itself.
      os == "linux" and Path.wildcard("/lib/ld-musl-*") != [] -> {:error, "#{p} with musl libc"}
      p in @platforms -> {:ok, p}
      true -> {:error, "#{p}, from #{arch}"}
    end
  end

  # --- download (like the esbuild hex package) ------------------------------

  @doc false
  def download!(url, dest) do
    for app <- [:inets, :ssl], do: {:ok, _} = Application.ensure_all_started(app)
    set_proxies()

    http_opts = [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 4,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ],
      autoredirect: true,
      timeout: 600_000,
      connect_timeout: 30_000
    ]

    File.rm(dest)
    request = {String.to_charlist(url), [{~c"user-agent", ~c"playwright_ex/#{@driver_version}"}]}

    case :httpc.request(:get, request, http_opts, stream: String.to_charlist(dest)) do
      {:ok, :saved_to_file} ->
        :ok

      {:ok, {{_, status, _}, _, _}} ->
        raise "Playwright.Driver.download!/2: download of #{url} failed, expected HTTP 200, got: HTTP #{status}"

      {:error, reason} ->
        raise "Playwright.Driver.download!/2: download of #{url} failed, got: #{inspect(reason)}"
    end
  end

  # Every download is https: the proxy is `HTTPS_PROXY`'s, else `https_proxy`'s.
  defp set_proxies do
    with proxy when is_binary(proxy) <- Enum.find_value(["HTTPS_PROXY", "https_proxy"], &System.get_env/1),
         %URI{host: host, port: port} when is_binary(host) <- URI.parse(proxy) do
      :httpc.set_options([{:https_proxy, {{String.to_charlist(host), port}, []}}])
    end
  end

  @config_keys [:executable, :node, :cache_dir]

  @doc false
  # `config :playwright, :driver`, validated: the defaults of the options.
  def config, do: Playwright.Application.config!(:driver, @config_keys)

  # An empty value (e.g. from an empty environment variable) counts as unset.
  defp option(opts, key), do: present(opts[key]) || present(config()[key])

  defp present(""), do: nil
  defp present(value), do: value
end

defmodule Playwright.Driver.ChecksumError do
  @moduledoc false
  defexception [:message]
end
