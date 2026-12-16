defmodule Playwright.RequestDifferentialTest do
  use ExUnit.Case, async: true

  import Playwright.Runtime.Heap
  alias Playwright.{APIRequest, APIRequestContext, APIResponse, Differential, TestServer}

  @tag :tmp_dir
  @tag :differential
  test "public POST options, outgoing protocol and decoded response", %{tmp_dir: tmp_dir} do
    server = start_supervised!({TestServer, dir_path: tmp_dir}) |> TestServer.server()
    start_supervised!({Playwright.Supervisor, name: __MODULE__})
    pw = Playwright.instance(__MODULE__)
    request = APIRequest.new_context!(Playwright.request(pw))

    for status <- [201, 422] do
      TestServer.set_route(server, "/#{status}", fn conn ->
        Plug.Conn.send_resp(conn, status, JSON.encode!(%{body: conn.assigns.post_body, status: status}))
      end)
    end

    parent = self()
    connection = get(pw, :_connection)
    forward = get(connection, :onmessage)

    put(connection, :onmessage, fn message ->
      if to_string(message.method) == "fetch",
        do: send(parent, {:wire, ["fetch", message.params, message.metadata.timeout]})

      forward.(message)
    end)

    inputs =
      for status <- [201, 422],
          opts <- [
            %{},
            %{data: "雪😀"},
            %{data: %{a: [1, true]}},
            %{data: false},
            %{data: "text", headers: %{"Content-Type" => "application/json"}},
            %{form: %{field: "a+b"}},
            %{timeout: 5000, maxRedirects: 0},
            %{maxRedirects: -1},
            %{form: %{}, data: "x"}
          ],
          do: ["post", "#{server.prefix}/#{status}", opts]

    # A rejected driver call as well as option errors raised before sending.
    Differential.compare(tmp_dir, [["post", "invalid URL", %{}] | inputs], fn [_, url, opts] ->
      options =
        Enum.map(opts, fn
          {:maxRedirects, n} -> {:max_redirects, n}
          option -> option
        end)

      case APIRequestContext.post(request, url, options) do
        {:ok, response} ->
          assert_received {:wire, wire}

          [
            wire,
            APIResponse.ok(response),
            APIResponse.status(response),
            APIResponse.status_text(response),
            APIResponse.json!(response)
          ]

        {:error, error} ->
          wire =
            receive do
              {:wire, wire} -> wire
            after
              0 -> nil
            end

          [wire, Exception.message(error)]
      end
    end)
  end
end
