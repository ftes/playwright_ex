defmodule Playwright.Isomorphic.FormatUrlDifferentialTest do
  use ExUnit.Case, async: true

  alias Playwright.Differential
  alias Playwright.Isomorphic.ProtocolFormatter
  alias Playwright.Isomorphic.UrlMatch
  alias Playwright.RegExp

  @moduletag :tmp_dir
  @moduletag :differential

  test "resolve, match and display navigation URLs", %{tmp_dir: dir} do
    inputs =
      for base <- ["https://Example.test:443/a/", "http://localhost:8080/a/b?q=1#old", "bad base"],
          url <- ["", "../page", "/root", "?q=2", "#new", "//CDN.test/path", "https://OTHER.test", "about:blank"],
          source <- ["page|root", "/a/", "test/$"],
          do: ["navigation", base, url, %{"$regexp" => [source, "i"]}]

    # URI.merge retains spaces, unlike WHATWG URL (#229).
    space = ["navigation", "https://example.test/a/", "two words", %{"$regexp" => ["%20", "i"]}]

    gap = %{
      js: %{"returned" => ["https://example.test/a/two%20words", true, "Navigate example.test/a/two%20words"]},
      elixir: %{"returned" => ["https://example.test/a/two words", false, "Navigate example.test/a/two words"]}
    }

    Differential.compare(
      dir,
      [space | inputs],
      fn [_, base, url, %{"$regexp" => [source, flags]}] ->
        resolved = UrlMatch.construct_url_based_on_base_url(base, url)
        call = %{type: "Frame", method: "goto", params: %{url: resolved}}

        [
          resolved,
          UrlMatch.url_matches(nil, base, resolved, RegExp.new(source, flags)),
          ProtocolFormatter.render_full_title_for_call(call)
        ]
      end,
      %{space => gap}
    )
  end

  test "call titles and report parameters", %{tmp_dir: dir} do
    calls = [
      %{type: "Frame", method: "click", params: %{selector: "main >> internal:text=\"雪\"s >> nth=0", clickCount: 2}},
      %{type: "Frame", method: "waitForTimeout", params: %{waitTimeout: 0}},
      %{type: "Frame", method: "setContent", params: %{html: "<p>hidden</p>"}},
      %{type: "Page", method: "custom", title: "Step", subtitle: ""}
    ]

    fills =
      for n <- 99..101, do: %{type: "Frame", method: "fill", params: %{selector: "#x", value: String.duplicate("😀", n)}}

    inputs = for call <- calls ++ fills, lang <- ["javascript", "python"], do: ["describeCall", call, lang]

    Differential.compare(dir, inputs, fn [_, call, lang] ->
      [ProtocolFormatter.render_full_title_for_call(call, lang), ProtocolFormatter.render_params_for_call(call, lang)]
    end)
  end
end
