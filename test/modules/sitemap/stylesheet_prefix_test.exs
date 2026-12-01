defmodule PhoenixKit.Modules.Sitemap.StylesheetPrefixTest do
  @moduledoc """
  The address of the sitemap's CSS files follows the configured `:url_prefix`. A site mounted
  at the root has the prefix `"/"`: the link must be `/assets/...`, not `//assets/...`, which
  a browser reads as another host.

  The prefix is swapped through the application env (it is cached in `:persistent_term`), so
  the module is not async. The controller is called directly: the test router is compiled
  with its own prefix.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.Config
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.HtmlGenerator
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Modules.Sitemap.Web.Controller

  setup do
    previous = Application.fetch_env(:phoenix_kit, :url_prefix)
    Config.clear_url_prefix_cache()

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :url_prefix, value)
        :error -> Application.delete_env(:phoenix_kit, :url_prefix)
      end

      Config.clear_url_prefix_cache()
    end)

    :ok
  end

  defp prefix(value) do
    Application.put_env(:phoenix_kit, :url_prefix, value)
    Config.clear_url_prefix_cache()
  end

  defp html_href do
    entries = [UrlEntry.new(%{loc: "https://example.com/a", title: "A", category: "Pages"})]
    {:ok, html} = HtmlGenerator.generate([style: "flat"], entries, :prefix_test, cache: false)
    [_, href] = Regex.run(~r/<link rel="stylesheet" href="([^"?]+)\?v=[^"]+">/, html)
    href
  end

  defp xsl_href(action, style) do
    conn = apply(Controller, action, [Plug.Test.conn(:get, "/"), %{"style" => style}])
    assert conn.status == 200
    [_, href] = Regex.run(~r/<link rel="stylesheet" href="([^"?]+)\?v=[^"]+"\/>/, conn.resp_body)
    href
  end

  for {value, expected} <- [
        {"/", ""},
        {"", ""},
        {"/phoenix_kit", "/phoenix_kit"},
        {"/app/kit", "/app/kit"}
      ] do
    test "prefix #{inspect(value)}: the links start with #{inspect(expected <> "/assets/")}" do
      prefix(unquote(value))

      assert html_href() == unquote(expected) <> "/assets/sitemap/html.css"

      assert xsl_href(:xsl_stylesheet, "minimal") ==
               unquote(expected) <> "/assets/sitemap/minimal.css"

      assert xsl_href(:xsl_index_stylesheet, "table") ==
               unquote(expected) <> "/assets/sitemap-index/table.css"
    end
  end

  test "XSL treats braces in the configured prefix as literal path characters" do
    prefix("/site{1+1}")
    assert xsl_href(:xsl_stylesheet, "table") == "/site{{1+1}}/assets/sitemap/table.css"
    assert html_href() == "/site{1+1}/assets/sitemap/html.css"
  end

  # The prefix is configured text: a character that would end the href attribute
  # (`&`, `"`, `<`) must arrive escaped in every href the prefix reaches — the XSL
  # the controller serves, the HTML page's <link> and the index's xml-stylesheet
  # line — or that document is broken for a browser.
  test "a prefix with markup characters is escaped in every href" do
    prefix(~S(/a&b"c<d))
    escaped = ~S(/a&amp;b&quot;c&lt;d)

    conn = Controller.xsl_stylesheet(Plug.Test.conn(:get, "/"), %{"style" => "minimal"})
    assert conn.status == 200
    assert conn.resp_body =~ ~s(href="#{escaped}/assets/sitemap/minimal.css?v=)
    refute conn.resp_body =~ ~S(href="/a&b"c<d)

    conn = Controller.xsl_index_stylesheet(Plug.Test.conn(:get, "/"), %{"style" => "table"})
    assert conn.status == 200
    assert conn.resp_body =~ ~s(href="#{escaped}/assets/sitemap-index/table.css?v=)

    entries = [UrlEntry.new(%{loc: "https://example.com/a", title: "A", category: "Pages"})]
    {:ok, html} = HtmlGenerator.generate([style: "flat"], entries, :prefix_test, cache: false)
    assert html =~ ~s(href="#{escaped}/assets/sitemap/html.css?v=)

    index = Generator.generate_index([], "https://example.com")
    assert index =~ ~s(href="#{escaped}/assets/sitemap-index/table?v=)
  end
end
