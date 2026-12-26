defmodule PhoenixKit.Modules.Sitemap.Web.Controller do
  @moduledoc """
  Controller for serving XML sitemaps with XSL styling.

  ## Endpoints

  - GET /{prefix}/sitemap.xml - sitemapindex (a `<urlset>` in flat mode)
  - GET /{prefix}/sitemap.xml?format=html - The HTML view (for iframe previews)
  - GET /{prefix}/sitemap.html - Redirects to sitemap.xml (deprecated)
  - GET /{prefix}/sitemaps/:filename - Per-module sitemap files
  - GET /{prefix}/assets/sitemap/:style - XSL stylesheets for urlset files; `<style>.css`
    is the CSS file that XSL links to, `html.css` the one of the HTML sitemap
  - GET /{prefix}/assets/sitemap-index/:style - XSL stylesheets for sitemapindex, and
    `<style>.css` for each
  - GET /indexnow-<key>.txt - The IndexNow key file, while IndexNow is on

  ## Serving

  Every sitemap file is served from this server's local copy of the published
  generation (`PhoenixKit.Modules.Sitemap.LocalStore`): a request reads an
  in-memory file list and sends a local file. It never builds the sitemap and
  never queries the database.

  - A file of the published set: `200` (gzipped when the client accepts it),
    `Cache-Control: public, max-age=3600` and an ETag from the content hash, the
    same on every server. A matching `If-None-Match` gets `304` before the file
    is touched.
  - A name the published set does not have: `404`, decided from memory.
  - Nothing to serve yet (the server just started, or nothing is published):
    `503` with `Retry-After`, and the server is told so it can fetch the copy or
    queue the first build.

  A request on a domain-mode host (one with a set of its own) is served from
  that host's set; every other host gets the default set.

  While the website password gate is on (`PhoenixKit.WebsiteAccess.Gate`), the
  sitemap files and the HTML sitemap answer `404` to an address the gate does
  not let through (`PhoenixKit.API.Auth.gated?/2`, as the public API): a
  closed pre-production site does not publish its URL list. The stylesheets
  and the IndexNow key file are not gated.
  """

  use PhoenixKitWeb, :controller

  require Logger

  alias PhoenixKit.API.Auth, as: APIAuth
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.IndexNow
  alias PhoenixKit.Modules.Sitemap.LocalStore
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.Modules.Sitemap.UrlEntry

  @cache_max_age 3600
  @retry_after_seconds 30
  @valid_xsl_styles ["table", "minimal"]
  # Only allow safe characters in filenames. `_` too: a source's default
  # file name is `sitemap-<source_name>`, and `:blog_posts` is a fine name.
  @filename_pattern ~r/\A[a-z0-9_-]+\z/

  plug :refuse_while_gated when action in [:xml, :module_sitemap, :html, :index_part]

  defp refuse_while_gated(conn, _opts) do
    if APIAuth.gated?(conn, :public) do
      conn |> send_plain_error(404, "Not found") |> halt()
    else
      conn
    end
  end

  @doc """
  Serves the sitemapindex XML (or, in flat mode, the one `<urlset>`).

  Query parameters:
  - `format=html` - The HTML view, in the style `style` (table, minimal) or the
    configured one
  """
  def xml(conn, params) do
    cond do
      not LocalStore.enabled?() ->
        send_plain_error(conn, 404, "Sitemap not available")

      Map.get(params, "format") == "html" ->
        style = xsl_to_html_style(xsl_style(params))
        serve_local(conn, Store.default_host(), Generator.html_file_name(style))

      true ->
        serve_local(conn, request_host(conn), "sitemap.xml")
    end
  end

  @doc """
  Serves per-module sitemap files from /sitemaps/:filename.

  Filename is validated to contain only `[a-z0-9-]` characters.
  The `.xml` extension is appended automatically.
  """
  def module_sitemap(conn, %{"filename" => raw_filename}) do
    # Strip .xml extension if provided in URL
    filename = String.trim_trailing(raw_filename, ".xml")

    cond do
      not LocalStore.enabled?() ->
        send_plain_error(conn, 404, "Sitemap not available")

      not Regex.match?(@filename_pattern, filename) ->
        send_plain_error(conn, 400, "Invalid filename")

      # A mapped host only ever resolves inside its own set (split chunks like
      # sitemap-2); never the default set's module files. In flat mode the
      # default set has no `sitemaps/` files, so they answer 404.
      true ->
        serve_local(conn, request_host(conn), Generator.module_file_name(filename))
    end
  end

  # The request host when the published sitemap has a set for it (domain
  # mode), else the default set's key. Read from memory: the DomainMode
  # provider is host code and is consulted only by the build.
  defp request_host(conn) do
    # "Example.FR." names the same host as the stored "example.fr".
    host = (conn.host || "") |> String.downcase() |> String.trim_trailing(".")
    if LocalStore.host?(host), do: host, else: Store.default_host()
  end

  @doc """
  Redirects to XML sitemap (deprecated).
  """
  def html(conn, _params) do
    if hidden?() do
      send_plain_error(conn, 404, "Sitemap not available")
    else
      # Routes.path/2 drops a root prefix ("/"); gluing it on by hand gave
      # "//sitemap.xml", which redirect/2 refuses.
      redirect(conn, to: Routes.path("/sitemap.xml", locale: :none))
    end
  end

  # `config :phoenix_kit, hide_disabled_routes: true` (off by default): the stylesheets and
  # the redirect above answer `404` too while the module is off, like the sitemap files do.
  # `LocalStore.enabled?/0` reads this server's snapshot, which a toggle refreshes.
  defp hidden?, do: PhoenixKit.Config.hide_disabled_routes?() and not LocalStore.enabled?()

  @doc """
  Serves XSL stylesheet files for urlset display.

  Available styles: table, minimal. `<style>.css` is the CSS file that XSL links to, and
  `html.css` the one of the HTML sitemap: the pages carry no inline `<style>`, which a
  Content-Security-Policy with a nonce would block.
  """
  def xsl_stylesheet(conn, params) do
    cond do
      hidden?() ->
        send_plain_error(conn, 404, "Stylesheet not found")

      params["style"] == "html.css" ->
        serve_css_file(conn, "sitemap-html.css")

      name = css_style(params["style"]) ->
        serve_css_file(conn, "sitemap-#{name}.css")

      css_request?(params["style"]) ->
        send_plain_error(conn, 404, "Stylesheet not found")

      params["style"] in @valid_xsl_styles ->
        serve_xsl_file(conn, "sitemap", params["style"])

      true ->
        serve_xsl_file(conn, "sitemap", "table")
    end
  end

  @doc """
  Serves XSL stylesheet files for sitemapindex display, and the CSS file each links to
  (`<style>.css`).
  """
  def xsl_index_stylesheet(conn, params) do
    cond do
      hidden?() ->
        send_plain_error(conn, 404, "Stylesheet not found")

      name = css_style(params["style"]) ->
        serve_css_file(conn, "sitemap-index-#{name}.css")

      css_request?(params["style"]) ->
        send_plain_error(conn, 404, "Stylesheet not found")

      params["style"] in @valid_xsl_styles ->
        serve_xsl_file(conn, "sitemap-index", params["style"])

      true ->
        serve_xsl_file(conn, "sitemap-index", "table")
    end
  end

  @doc """
  Legacy: Serves sitemap index part files.

  Kept for backward compatibility. New architecture uses /sitemaps/:filename.
  """
  def index_part(conn, %{"index" => index_str}) do
    filename = String.trim_trailing(index_str, ".xml")

    cond do
      not LocalStore.enabled?() ->
        send_plain_error(conn, 404, "Sitemap not available")

      Regex.match?(@filename_pattern, filename) ->
        serve_local(conn, request_host(conn), Generator.module_file_name(filename))

      true ->
        send_plain_error(conn, 400, "Invalid sitemap index")
    end
  end

  # ── Private: serving the local copy ────────────────────────────────

  defp serve_local(conn, host, name) do
    case LocalStore.lookup(host, name) do
      {:ok, file} ->
        serve_file(conn, file)

      :not_found ->
        send_plain_error(conn, 404, "Sitemap not found")

      :unavailable ->
        LocalStore.notify_missing()

        send_unavailable(conn)
    end
  end

  # Keeps whatever Vary the host's pipeline already set.
  defp add_vary(conn, value) do
    case get_resp_header(conn, "vary") do
      [] -> put_resp_header(conn, "vary", value)
      [existing | _] -> put_resp_header(conn, "vary", existing <> ", " <> value)
    end
  end

  # 304 before the file is touched; the gzipped copy when the client takes it.
  defp serve_file(conn, file) do
    gzip? = accepts_gzip?(conn)
    etag = if gzip?, do: file.gz_etag, else: file.etag
    conn = add_vary(conn, "accept-encoding")

    if client_has_fresh_cache?(conn, etag) do
      send_not_modified(conn, etag)
    else
      conn =
        conn
        |> put_resp_content_type(file.content_type)
        |> put_resp_header("cache-control", "public, max-age=#{@cache_max_age}")
        |> put_resp_header("etag", etag)

      if gzip? do
        conn
        |> put_resp_header("content-encoding", "gzip")
        |> send_local_file(file.gz_path)
      else
        send_local_file(conn, file.path)
      end
    end
  end

  # The file can only be gone if something removed it under us (a tmp
  # cleaner): the server copies it again, and the client retries.
  defp send_local_file(conn, path) do
    send_file(conn, 200, path)
  rescue
    error in [File.Error, ErlangError, ArgumentError] ->
      Logger.warning("SitemapController: local sitemap file unreadable: #{inspect(error)}")
      LocalStore.notify_missing()

      conn
      |> delete_resp_header("content-encoding")
      |> delete_resp_header("etag")
      |> send_unavailable()
  end

  # Never cacheable: a shared cache must not keep a 503 for the file's hour.
  defp send_unavailable(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("retry-after", Integer.to_string(@retry_after_seconds))
    |> send_plain_error(503, "Sitemap is being generated, retry shortly")
  end

  # `q=0`, `q=0.0`, `q=0.000`: the client refuses this coding.
  defp zero_quality?(param) do
    case param |> String.trim() |> String.split("=", parts: 2) do
      ["q", value] -> Regex.match?(~r/\A0(\.0{0,3})?\z/, String.trim(value))
      _ -> false
    end
  end

  defp accepts_gzip?(conn) do
    conn
    |> get_req_header("accept-encoding")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.any?(fn coding ->
      case coding |> String.trim() |> String.downcase() |> String.split(";") do
        ["gzip" | params] -> not Enum.any?(params, &zero_quality?/1)
        _ -> false
      end
    end)
  end

  # ── Private: XSL serving ───────────────────────────────────────────

  # "table.css" -> "table", for the styles there are; nil otherwise.
  defp css_style(style) when is_binary(style) do
    with [name, "css"] <- String.split(style, "."),
         true <- name in @valid_xsl_styles do
      name
    else
      _ -> nil
    end
  end

  defp css_style(_style), do: nil

  # A name ending in `.css` that is none of ours: `404`, not the default XSL that an
  # unknown style gets.
  defp css_request?(style) when is_binary(style),
    do: style |> String.downcase() |> String.ends_with?(".css")

  defp css_request?(_style), do: false

  # A link in the page an XSL file produces resolves against the sitemap file, not against
  # the XSL, so the XSL names its CSS file by an absolute path: under the URL prefix, where
  # these routes always are (as the generator names the XSL itself). The prefix is
  # configured text, so the href is XML-escaped for the attribute it lands in.
  defp css_href(dir, style) do
    (Routes.path("/assets/#{dir}/#{style}.css", locale: :none) <>
       "?v=#{Application.spec(:phoenix_kit, :vsn)}")
    # Literal result attributes in XSL interpret braces as XPath expressions.
    |> String.replace("{", "{{")
    |> String.replace("}", "}}")
    |> UrlEntry.escape_xml()
  end

  defp serve_css_file(conn, css_filename) do
    css_path = Application.app_dir(:phoenix_kit, "priv/static/assets/#{css_filename}")

    case File.read(css_path) do
      {:ok, content} ->
        conn
        |> put_resp_content_type("text/css")
        |> put_resp_header("cache-control", "public, max-age=86400")
        |> send_resp(200, content)

      {:error, _} ->
        send_plain_error(conn, 404, "Stylesheet not found")
    end
  end

  # `dir` is the route's directory ("sitemap" or "sitemap-index"), `style` one of
  # `@valid_xsl_styles`: the file is `<dir>-<style>.xsl`.
  defp serve_xsl_file(conn, dir, style) do
    xsl_path = Application.app_dir(:phoenix_kit, "priv/static/assets/#{dir}-#{style}.xsl")

    if File.exists?(xsl_path) do
      content =
        xsl_path
        |> File.read!()
        |> String.replace("__SITEMAP_CSS__", css_href(dir, style))

      conn
      |> put_resp_content_type("application/xslt+xml")
      |> put_resp_header("cache-control", "public, max-age=86400")
      |> send_resp(200, content)
    else
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(404, "Stylesheet not found")
    end
  end

  # ── Private: Helpers ───────────────────────────────────────────────

  defp xsl_to_html_style("minimal"), do: "flat"
  defp xsl_to_html_style(_), do: "grouped"

  # `If-None-Match` is `*` or a list of quoted tags (which may hold commas),
  # and a proxy may have weakened ours.
  defp client_has_fresh_cache?(conn, etag) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.any?(fn header ->
      String.trim(header) == "*" or
        ~r/(?:W\/)?("[^"]*")/
        |> Regex.scan(header, capture: :all_but_first)
        |> Enum.any?(&(&1 == [etag]))
    end)
  end

  defp send_not_modified(conn, etag) do
    conn
    |> put_resp_header("etag", etag)
    |> put_resp_header("cache-control", "public, max-age=#{@cache_max_age}")
    |> send_resp(304, "")
  end

  @doc """
  Serves the IndexNow key file, `/indexnow-<key>.txt`: the key as plain text, only for
  the current key and only while the Sitemap module and IndexNow are on
  (`PhoenixKit.Modules.Sitemap.IndexNow`, through the settings cache). Anything else
  under `/indexnow-` is a `404`.
  """
  def indexnow_key(conn, %{"key" => name}) do
    case IndexNow.key_file(name) do
      {:ok, key} ->
        conn
        |> put_resp_content_type("text/plain")
        |> put_resp_header("cache-control", "no-cache")
        |> send_resp(200, key)

      :error ->
        send_plain_error(conn, 404, "Not found")
    end
  end

  defp send_plain_error(conn, status, message) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(status, message)
  end

  # The XSL style asked for, else the one the HTML style setting implies (one
  # cached settings read).
  defp xsl_style(params) do
    case Map.get(params, "style") do
      style when style in @valid_xsl_styles -> style
      _ -> xsl_style_for(Sitemap.get_html_style())
    end
  end

  defp xsl_style_for("grouped"), do: "table"
  defp xsl_style_for("flat"), do: "minimal"
  defp xsl_style_for(style) when style in @valid_xsl_styles, do: style
  defp xsl_style_for(_), do: "table"
end
