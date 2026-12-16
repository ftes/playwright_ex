defmodule Playwright.Isomorphic.HttpUtilsTest do
  use ExUnit.Case, async: true

  alias Playwright.Isomorphic.Headers
  alias Playwright.Isomorphic.MimeType

  test "an empty separator disables splitting, an empty cookie override uses the default" do
    headers = %{"Set-Cookie" => " a, b "}
    assert Headers.headers_object_to_array(headers, "") == [%{name: "Set-Cookie", value: " a, b "}]

    assert Headers.headers_object_to_array(headers, ",", "") == [
             %{name: "Set-Cookie", value: "a"},
             %{name: "Set-Cookie", value: "b"}
           ]
  end

  test "JS trim removes BOM but preserves NEL in split values and MIME subtypes" do
    assert Headers.headers_object_to_array(%{"X" => "\uFEFFa\u0085"}, ",") == [%{name: "X", value: "a\u0085"}]
    assert MimeType.get_extension_for_mime_type("image/jpeg\uFEFF") == "jpg"
    assert MimeType.get_extension_for_mime_type("image/jpeg\u0085") == "jpeg"
  end

  test "string assignment ignores __proto__ after optional case folding" do
    headers = [%{name: "__proto__", value: "a"}, %{name: "__PROTO__", value: "b"}]
    assert Headers.headers_array_to_object(headers, false) == %{"__PROTO__" => "b"}
    assert Headers.headers_array_to_object(headers, true) == %{}
  end

  test "MIME charset separators accept JS whitespace" do
    assert MimeType.is_xml_mime_type("application/xml;\u00A0charset=utf-8")
    assert MimeType.is_json_mime_type("application/json;\uFEFFcharset=utf-8")
    refute MimeType.is_textual_mime_type("application/json;\u0085charset=utf-8")
  end

  test "MIME wildcards and end anchors reject line terminators" do
    for ending <- ["\r", "\n", "\u2028", "\u2029"] do
      refute MimeType.is_json_mime_type("application/json" <> ending)
      refute MimeType.is_textual_mime_type("application/json" <> ending)
      refute MimeType.is_xml_mime_type("application/a#{ending}+xml")
      refute MimeType.is_textual_mime_type("text/a#{ending}b")
      refute MimeType.is_json_mime_type("application/json;charset=utf#{ending}8")
    end
  end
end
