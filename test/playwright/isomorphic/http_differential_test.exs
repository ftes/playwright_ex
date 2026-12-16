defmodule Playwright.Isomorphic.HttpDifferentialTest do
  use ExUnit.Case, async: true

  alias Playwright.Differential
  alias Playwright.Isomorphic.Headers
  alias Playwright.Isomorphic.MimeType

  @moduletag :tmp_dir
  @moduletag :differential

  test "header round trips split only the first Set-Cookie", %{tmp_dir: dir} do
    inputs =
      for first <- ["a=1", "a=1,2\r\n b=2\n"], separators <- [[], [""], [","], [",", ""], [",", "\n"]] do
        headers = %{
          "Accept" => " \uFEFFa\u0085, ,b,",
          "SET-cookie" => first,
          "Set-Cookie" => "c=3\nd=4",
          "__proto__" => "v"
        }

        ["headers", headers | separators]
      end

    Differential.compare(dir, inputs, fn [_ | args] ->
      array = apply(Headers, :headers_object_to_array, args)
      split = Headers.split_set_cookie_header(array)
      [array, split, Headers.headers_array_to_object(split, false), Headers.headers_array_to_object(split, true)]
    end)
  end

  test "MIME inference, classification and extensions", %{tmp_dir: dir} do
    paths = ~w(json .JSON a.jsonld a.xml a.svg 雪.Js a.txt a.jpeg a.tar.gz a.mp4 a.png?q=1 a.b/c a. x.unknown)
    types = ~w(invalid text/ text/x-json text/xml application/a+b+xml application/x-foo.2 application/graphql a/b/c a/雪)
    inferred = for path <- paths, type = MimeType.get_mime_type_for_path(path), do: type
    methods = ~w(isJsonMimeType isXmlMimeType isTextualMimeType getExtensionForMimeType)
    suffixes = ["", ";charset=", "; charset=utf-8", "; version=1", "\n", ";\u00A0charset=utf-8", ";\u0085charset=utf-8"]
    inputs = for type <- types ++ inferred, suffix <- suffixes, method <- methods, do: [method, type <> suffix]

    Differential.compare(dir, Enum.map(paths, &["getMimeTypeForPath", &1]) ++ inputs, fn
      ["getMimeTypeForPath", path] -> MimeType.get_mime_type_for_path(path)
      ["isJsonMimeType", type] -> MimeType.is_json_mime_type(type)
      ["isXmlMimeType", type] -> MimeType.is_xml_mime_type(type)
      ["isTextualMimeType", type] -> MimeType.is_textual_mime_type(type)
      ["getExtensionForMimeType", type] -> MimeType.get_extension_for_mime_type(type)
    end)
  end
end
