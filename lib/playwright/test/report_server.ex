defmodule Playwright.Test.ReportServer do
  @moduledoc false
  # Elixir only: upstream's `serveFolder` (`packages/utils/httpServer.ts`), which
  # `Playwright.Test.HTMLFormatter.show_html_report/4` serves the HTML report with: a static
  # file server (OTP's `:httpd`), as the trace viewer's service worker needs HTTP.

  # The report's and the trace viewer's files.
  @mime_types [
    {~c"html", ~c"text/html; charset=utf-8"},
    {~c"js", ~c"text/javascript; charset=utf-8"},
    {~c"mjs", ~c"text/javascript; charset=utf-8"},
    {~c"css", ~c"text/css; charset=utf-8"},
    {~c"json", ~c"application/json"},
    {~c"webmanifest", ~c"application/manifest+json"},
    {~c"svg", ~c"image/svg+xml"},
    {~c"ttf", ~c"font/ttf"},
    {~c"png", ~c"image/png"},
    {~c"jpg", ~c"image/jpeg"},
    {~c"jpeg", ~c"image/jpeg"},
    {~c"webm", ~c"video/webm"},
    {~c"zip", ~c"application/zip"},
    {~c"md", ~c"text/markdown; charset=utf-8"},
    {~c"txt", ~c"text/plain; charset=utf-8"}
  ]

  @doc """
  Serves `folder` on `host` and `port` (`nil`: `preferred_port` if free, else any), returns its
  URL (`http://host:port/`). The server stops when the calling process exits.
  """
  def serve_folder(folder, host, port, preferred_port \\ nil) do
    {:ok, _} = Application.ensure_all_started(:inets)
    folder = Path.expand(folder)

    # `preferredPort`: it, else any (a given `port` is the only one).
    {:ok, pid} =
      case {port, preferred_port} do
        {nil, nil} -> start(folder, host, 0)
        {nil, preferred} -> with {:error, _} <- start(folder, host, preferred), do: start(folder, host, 0)
        {port, _preferred} -> start(folder, host, port)
      end

    # `:inets` supervises the service, so a link doesn't end it: an owner stops it when the caller
    # exits.
    caller = self()

    spawn(fn ->
      ref = Process.monitor(caller)

      receive do
        {:DOWN, ^ref, :process, _caller, _reason} -> :inets.stop(:httpd, pid)
      end
    end)

    [port: actual_port] = :httpd.info(pid, [:port])
    # `_rootUrlHumanReadable`. deviation: an IPv6 literal in brackets (upstream's
    # `http://::1:9323/` is no URL to open).
    "http://#{if ipv6_literal?(host), do: "[#{host}]", else: host}:#{actual_port}/"
  end

  defp start(folder, host, port) do
    {family, address} = address(host)

    :inets.start(:httpd,
      port: port,
      ipfamily: family,
      bind_address: address,
      server_name: ~c"playwright-report",
      server_root: String.to_charlist(folder),
      document_root: String.to_charlist(folder),
      directory_index: [~c"index.html"],
      # The guard after `:mod_alias`, which resolves the request's file (`real_name`), before
      # `:mod_get`/`:mod_head`, which serve that file.
      modules: [:mod_alias, __MODULE__.HostCheck, :mod_get, :mod_head],
      playwright_allowed_hosts: compute_allowed_hosts(host, :inet.ntoa(address) |> to_string()),
      mime_types: @mime_types,
      default_type: ~c"application/octet-stream"
    )
  end

  # Node's `listen(port, host)`: an IPv4 address of `host`, else an IPv6 one (`::1`).
  defp address(host) do
    case :inet.getaddr(String.to_charlist(host), :inet) do
      {:ok, address} ->
        {:inet, address}

      {:error, _} ->
        {:ok, address} = :inet.getaddr(String.to_charlist(host), :inet6)
        {:inet6, address}
    end
  end

  defp ipv6_literal?(host), do: match?({:ok, {_, _, _, _, _, _, _, _}}, :inet.parse_address(String.to_charlist(host)))

  @doc false
  # `computeAllowedHosts(requested, bound)`: the Host headers a loopback server accepts (against
  # DNS rebinding), `nil` (any) for one bound to a public address.
  def compute_allowed_hosts(requested, bound) do
    loopback? = &(&1 != nil and String.downcase(&1) in ["127.0.0.1", "::1", "localhost"])

    cond do
      not loopback?.(requested) and requested != nil -> nil
      not loopback?.(bound) and requested == nil -> nil
      true -> ["localhost", "127.0.0.1", "[::1]"]
    end
  end

  @doc false
  # `isAllowedHost(request, allowedHosts)`: the hostname of the request's Host header.
  def allowed_host?(_host_header, nil), do: true
  def allowed_host?(nil, _allowed_hosts), do: false

  def allowed_host?(host_header, allowed_hosts) do
    host = String.downcase(host_header)

    hostname =
      case host do
        "[" <> _ ->
          case :binary.match(host, "]") do
            {end_, 1} -> binary_part(host, 0, end_ + 1)
            :nomatch -> host
          end

        _ ->
          host |> String.split(":", parts: 2) |> hd()
      end

    hostname in allowed_hosts
  end

  @doc false
  # `serveFile`'s check (`isRealPathInside(staticRoot, absoluteFilePath)`) of the file `path` to
  # serve: the one `:mod_get` and `:mod_head` open (`HostCheck`), so a symlink in the report can't
  # reach out of it.
  def inside_root?(root, path), do: Playwright.Test.SafeFs.inside?(root, path)

  defmodule HostCheck do
    @moduledoc false
    # The `:httpd` module of the Host check (`httpServer.ts`'s `isAllowedHost`) and the root check
    # (`serveFile`'s `isRealPathInside`) of the file `:mod_alias` resolved: `403 Forbidden`.
    require Record
    Record.defrecordp(:mod, Record.extract(:mod, from_lib: "inets/include/httpd.hrl"))

    def unquote(:do)(mod_data) do
      config = mod(mod_data, :config_db)
      allowed = :httpd_util.lookup(config, :playwright_allowed_hosts)
      root = to_string(:httpd_util.lookup(config, :document_root))
      host = mod(mod_data, :parsed_header) |> List.keyfind(~c"host", 0) |> then(&(&1 && to_string(elem(&1, 1))))
      # The file `:mod_get` and `:mod_head` serve: they call this, which takes `:mod_alias`'s
      # `real_name` (one computation of the path, no second parser).
      path = :mod_alias.path(mod(mod_data, :data), config, mod(mod_data, :request_uri))

      if Playwright.Test.ReportServer.allowed_host?(host, allowed) and
           Playwright.Test.ReportServer.inside_root?(root, to_string(path)),
         do: {:proceed, mod(mod_data, :data)},
         else: {:break, [{:response, {403, ~c"Forbidden"}}]}
    end
  end
end
