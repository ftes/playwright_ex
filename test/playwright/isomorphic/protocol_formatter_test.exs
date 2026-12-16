defmodule Playwright.Isomorphic.ProtocolFormatterTest do
  # The titles, subtitles and params of the `pw:api` steps (upstream's protocolFormatter, which
  # has no spec of its own: its traces are checked in tests/playwright-test).
  use ExUnit.Case, async: true

  alias Playwright.Isomorphic.ProtocolFormatter

  defp call(type, method, params \\ %{}, extra \\ %{}),
    do: Map.merge(%{type: type, method: method, params: params}, extra)

  test "a title and subtitle from the metainfo, the selector as a locator" do
    click = call("Frame", "click", %{selector: "internal:role=button[name=\"Go\"i]", button: "right"})
    assert ProtocolFormatter.render_title_for_call(click) == "Click"
    assert ProtocolFormatter.render_subtitle_for_call(click) == "getByRole('button', { name: 'Go' })"
    assert ProtocolFormatter.render_full_title_for_call(click) == "Click getByRole('button', { name: 'Go' })"

    assert ProtocolFormatter.render_params_for_call(click) == %{
             "locator" => "getByRole('button', { name: 'Go' })",
             "button" => "right"
           }

    assert ProtocolFormatter.render_full_title_for_call(click, "python") == ~s[Click get_by_role("button", name="Go")]
  end

  test "an empty subtitle adds no trailing space to the title" do
    metadata = %{type: "Page", method: "custom", title: "Step", subtitle: ""}
    assert ProtocolFormatter.render_subtitle_for_call(metadata) == ""
    assert ProtocolFormatter.render_full_title_for_call(metadata) == "Step"
  end

  test "a param in the title, alternatives, newlines escaped, an unresolved subtitle left out" do
    assert ProtocolFormatter.render_title_for_call(call("Frame", "type", %{text: "a\nb"})) == ~s(Type "a\\nb")
    clock = call("BrowserContext", "clockRunFor", %{ticksString: "01:00"})
    assert ProtocolFormatter.render_title_for_call(clock) == ~s(Run clock "01:00")

    assert ProtocolFormatter.render_title_for_call(call("BrowserContext", "clockRunFor")) ==
             ~s(Run clock "{ticksNumber|ticksString}")

    assert ProtocolFormatter.render_subtitle_for_call(call("Frame", "click")) == nil
    assert ProtocolFormatter.render_subtitle_for_call(call("Frame", "setContent")) == nil
  end

  test "the call's own title wins, and a method without metainfo is its name" do
    assert ProtocolFormatter.render_title_for_call(
             call("Page", "__waitInfo__", %{}, %{title: ~s(Wait for event "page")})
           ) ==
             ~s(Wait for event "page")

    assert ProtocolFormatter.render_title_for_call(call("Page", "noSuchMethod")) == "noSuchMethod"
  end

  test "a placeholder in a call's own title makes no atom" do
    name = "not_an_atom_#{System.unique_integer([:positive])}"
    title = ~s(Wait for event "{#{name}}")
    assert ProtocolFormatter.render_title_for_call(call("Page", "__waitInfo__", %{}, %{title: title})) == title
    assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
  end

  test "urls: host, path and query; data: and about: URLs; a relative one as is" do
    goto = &ProtocolFormatter.render_subtitle_for_call(call("Frame", "goto", %{url: &1}))
    assert goto.("https://Example.com:443/a/b?q=1#h") == "example.com/a/b?q=1"
    assert goto.("http://localhost:8907") == "localhost:8907/"
    assert goto.("data:text/html,<p>x</p>") == "data:"
    assert goto.("about:blank") == "about:blank"
    assert goto.("/relative") == "/relative"
    assert goto.("http://[::1]:8080/a") == "[::1]:8080/a"
    # As JS's URL serializes an IPv6 address: the first longest run of zeros compressed, lowercase
    # hex, an embedded IPv4 address in hex.
    assert goto.("http://[0:0::1]:8080/a") == "[::1]:8080/a"
    assert goto.("http://[2001:DB8:0:0:1:0:0:1]/") == "[2001:db8::1:0:0:1]/"
    assert goto.("http://[1:0:0:2:0:0:3:4]/") == "[1::2:0:0:3:4]/"
    assert goto.("http://[::FFFF:1.2.3.4]/") == "[::ffff:102:304]/"
  end

  test "params: renamed, nested, selectors as locators, long strings truncated, none is nil" do
    assert ProtocolFormatter.render_params_for_call(call("Frame", "waitForTimeout", %{waitTimeout: 100})) == %{
             "timeout" => 100
           }

    assert ProtocolFormatter.render_params_for_call(call("Frame", "setContent", %{html: "<p>"})) == nil
    long = String.duplicate("x", 250)
    assert %{"url" => url} = ProtocolFormatter.render_params_for_call(call("Frame", "addScriptTag", %{url: long}))
    assert url == String.duplicate("x", 200) <> "…"
    # JS counts UTF-16 code units: two for an emoji, one for each code point of "é" as e and ´.
    assert ProtocolFormatter.truncate_param(String.duplicate("😀", 150)) == String.duplicate("😀", 100) <> "…"
    assert ProtocolFormatter.truncate_param(String.duplicate("e\u0301", 150)) == String.duplicate("e\u0301", 100) <> "…"
    assert ProtocolFormatter.truncate_param(String.duplicate("😀", 100)) == String.duplicate("😀", 100)
    # The emoji cut in half is left out.
    assert ProtocolFormatter.truncate_param("x" <> String.duplicate("😀", 150)) ==
             "x" <> String.duplicate("😀", 99) <> "…"

    assert ProtocolFormatter.render_params_for_call(call("Frame", "click")) == nil
    assert ProtocolFormatter.render_params_for_call(%{type: "Frame", method: "click"}) == nil
  end

  test "a param path indexes into lists, as into JS arrays" do
    params = %{files: [%{name: "a.txt"}, %{name: "b.txt"}], tags: ["x", :null]}
    assert ProtocolFormatter.format_protocol_param(params, "files.1.name") == "b.txt"
    assert ProtocolFormatter.format_protocol_param(params, "files.length") == "2"
    assert ProtocolFormatter.format_protocol_param(params, "tags.1") == "null"
    assert ProtocolFormatter.format_protocol_param(params, "tags.2") == nil
    assert ProtocolFormatter.format_protocol_param(params, "tags.01") == nil
    assert ProtocolFormatter.format_protocol_param(params, "tags.0.length") == nil
  end

  test "a group, of the methods that have one" do
    assert ProtocolFormatter.get_action_group(call("Frame", "isVisible")) == "getter"
    assert ProtocolFormatter.get_action_group(call("Frame", "click")) == nil
  end
end
