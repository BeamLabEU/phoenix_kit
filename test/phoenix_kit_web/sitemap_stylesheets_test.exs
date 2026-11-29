defmodule PhoenixKitWeb.SitemapStylesheetsTest do
  @moduledoc """
  The sitemap in a browser under a Content-Security-Policy with a nonce: the XSL files and
  the HTML sitemap carry no inline `<style>` (nothing could put a nonce on it), they link to
  CSS files served by the routes of the XSL files themselves.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Modules.Sitemap.HtmlGenerator
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Utils.Routes

  defp css_type?(conn),
    do: conn |> get_resp_header("content-type") |> hd() |> String.starts_with?("text/css")

  defp xsl_type?(conn),
    do:
      conn
      |> get_resp_header("content-type")
      |> hd()
      |> String.starts_with?("application/xslt+xml")

  for {dir, style} <- [
        {"sitemap", "table"},
        {"sitemap", "minimal"},
        {"sitemap-index", "table"},
        {"sitemap-index", "minimal"}
      ] do
    test "/assets/#{dir}/#{style}: the XSL links to its CSS file, which is served", %{conn: conn} do
      xsl = get(conn, "/assets/#{unquote(dir)}/#{unquote(style)}")

      assert xsl.status == 200
      assert xsl_type?(xsl)
      refute xsl.resp_body =~ "<style"
      refute xsl.resp_body =~ "__SITEMAP_CSS__"

      [_, href] = Regex.run(~r/<link rel="stylesheet" href="([^"]+)"\/>/, xsl.resp_body)
      prefix = Routes.path("/assets/#{unquote(dir)}", locale: :none)
      assert String.starts_with?(href, "#{prefix}/#{unquote(style)}.css?v=")

      css = get(build_conn(), href)

      assert css.status == 200
      assert css_type?(css)
      assert css.resp_body =~ "body {"
      refute css.resp_body =~ "<"
    end
  end

  test "an unknown name with .css is not served as CSS", %{conn: conn} do
    for path <- [
          "/assets/sitemap/other.css",
          "/assets/sitemap/table.css.css",
          "/assets/sitemap-index/html.css"
        ] do
      refute conn |> get(path) |> css_type?(), path
    end
  end

  test "the HTML sitemap links to its CSS file and carries no inline style", %{conn: conn} do
    entries = [UrlEntry.new(%{loc: "https://example.com/a", title: "A", category: "Pages"})]

    for style <- ["flat", "grouped", "hierarchical"] do
      {:ok, html} =
        HtmlGenerator.generate([style: style], entries, :sitemap_stylesheets_test, cache: false)

      refute html =~ "<style", style
      [_, href] = Regex.run(~r/<link rel="stylesheet" href="([^"]+)">/, html)
      assert href =~ ~r"/assets/sitemap/html\.css\?v=", style

      css = get(conn, href)
      assert css.status == 200
      assert css_type?(css)
      assert css.resp_body =~ ".card-body"
    end
  end
end
