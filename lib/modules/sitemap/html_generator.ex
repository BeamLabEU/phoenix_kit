defmodule PhoenixKit.Modules.Sitemap.HtmlGenerator do
  @moduledoc """
  HTML sitemap renderer for PhoenixKit.

  Generates human-readable HTML sitemaps in three styles:
  - **hierarchical** - grouped by category, then by first letter
  - **grouped** - grouped by category/source
  - **flat** - single alphabetical list with multi-column layout

  The build job renders the `grouped` and `flat` views and stores them with
  the XML files (`Sitemap.Store`); `?format=html` serves those. Calling
  `Generator.generate_html/1` directly renders on the spot, cached in ETS via
  `Cache`.

  The page is not self-contained: it links to its stylesheet at
  `<prefix>/assets/sitemap/html.css`, which the sitemap controller serves. Saved to a file or
  shown where that route does not answer on the same origin, it is unstyled.
  """

  alias PhoenixKit.Modules.Sitemap.Cache
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Utils.Routes

  @doc """
  Renders an HTML sitemap from pre-collected URL entries.

  Validation and cache lookup are handled by the caller (`Generator.generate_html/1`).
  This function only renders HTML and optionally caches the result.

  ## Parameters

  - `opts` - Options (`:style`, `:title`, `:streamed_files` — the XML files
    of streaming sources, `[%{filename, url_count, loc}]`, shown as links
    with their URL counts instead of their URLs)
  - `entries` - Pre-collected URL entries
  - `cache_key` - Atom key for ETS cache storage
  - `cache_opts` - Optional: `[cache: false]` to skip caching
  """
  @spec generate(keyword(), [UrlEntry.t()], atom(), keyword()) :: {:ok, String.t()}
  def generate(opts, entries, cache_key, cache_opts \\ []) when is_list(entries) do
    style = Keyword.get(opts, :style, "hierarchical")
    title = Keyword.get(opts, :title, "Sitemap")
    cache_enabled = Keyword.get(cache_opts, :cache, true)
    streamed = streamed_section(Keyword.get(opts, :streamed_files, []))

    html =
      case style do
        "hierarchical" -> render_hierarchical(entries, title, streamed)
        "grouped" -> render_grouped(entries, title, streamed)
        "flat" -> render_flat(entries, title, streamed)
      end

    if cache_enabled, do: Cache.put(cache_key, html)

    {:ok, html}
  end

  # ── Internal: rendering ───────────────────────────────────────────

  defp render_hierarchical(entries, title, streamed) do
    grouped =
      entries
      |> Enum.group_by(fn entry -> entry.category || "Other" end)
      |> Enum.sort_by(fn {category, _} -> category end)

    category_sections =
      Enum.map_join(grouped, "\n", fn {category, category_entries} ->
        letter_groups =
          category_entries
          |> Enum.group_by(fn entry ->
            t = entry.title || entry.loc
            String.upcase(String.at(t, 0) || "")
          end)
          |> Enum.sort_by(fn {letter, _} -> letter end)

        letter_sections =
          Enum.map_join(letter_groups, "\n", fn {letter, letter_entries} ->
            links =
              letter_entries
              |> Enum.sort_by(fn entry -> entry.title || entry.loc end)
              |> Enum.map_join("\n          ", &render_link/1)

            """
                  <div class="mb-4">
                    <h4 class="text-sm font-semibold text-muted mb-2">#{letter}</h4>
                    <ul class="ml-4 space-y-1">
                      #{links}
                    </ul>
                  </div>
            """
          end)

        """
              <div class="card mb-4">
                <div class="card-body">
                  <h3 class="card-title text-lg">#{UrlEntry.escape_xml(category)}</h3>
                  <div class="mt-2">
        #{letter_sections}
                  </div>
                </div>
              </div>
        """
      end)

    """
    <!DOCTYPE html>
    <html>
      <head>
    #{html_head(title)}</head>
      <body>
        <div class="container px-4 py-8 max-w-6xl">
          <h1 class="text-4xl font-bold mb-8 text-center">#{UrlEntry.escape_xml(title)}</h1>
          <div class="grid md:grid-cols-2 gap-4">
    #{category_sections}
          </div>
    #{streamed}
        </div>
      </body>
    </html>
    """
  end

  defp render_grouped(entries, title, streamed) do
    grouped =
      entries
      |> Enum.group_by(fn entry ->
        entry.category || (entry.source && to_string(entry.source)) || "Other"
      end)
      |> Enum.sort_by(fn {group, _} -> group end)

    sections =
      Enum.map_join(grouped, "\n", fn {group, group_entries} ->
        links =
          group_entries
          |> Enum.sort_by(fn entry -> entry.title || entry.loc end)
          |> Enum.map_join("\n          ", &render_link/1)

        """
              <div class="card mb-6">
                <div class="card-body">
                  <h2 class="card-title">#{UrlEntry.escape_xml(group)}</h2>
                  <ul class="list-disc list-inside space-y-2 mt-2">
        #{links}
                  </ul>
                  <div class="text-sm text-muted mt-2">
                    #{length(group_entries)} page#{if length(group_entries) != 1, do: "s", else: ""}
                  </div>
                </div>
              </div>
        """
      end)

    """
    <!DOCTYPE html>
    <html>
      <head>
    #{html_head(title)}</head>
      <body>
        <div class="container px-4 py-8 max-w-4xl">
          <h1 class="text-4xl font-bold mb-8 text-center">#{UrlEntry.escape_xml(title)}</h1>
    #{sections}
    #{streamed}
        </div>
      </body>
    </html>
    """
  end

  defp render_flat(entries, title, streamed) do
    links =
      entries
      |> Enum.sort_by(fn entry -> entry.title || entry.loc end)
      |> Enum.map_join("\n          ", &render_link/1)

    """
    <!DOCTYPE html>
    <html>
      <head>
    #{html_head(title)}</head>
      <body>
        <div class="container px-4 py-8 max-w-4xl">
          <h1 class="text-4xl font-bold mb-8 text-center">#{UrlEntry.escape_xml(title)}</h1>
          <div class="card">
            <div class="card-body">
              <p class="text-muted mb-4">Total: #{length(entries)} pages</p>
              <ul class="list-disc list-inside space-y-2 columns-1 md:columns-2 lg:columns-3">
    #{links}
              </ul>
            </div>
          </div>
    #{streamed}
        </div>
      </body>
    </html>
    """
  end

  # ── Shared helpers ────────────────────────────────────────────────

  # Streaming sources can hold millions of URLs: link their XML files with a
  # count rather than rendering one <li> per URL.
  defp streamed_section([]), do: ""

  defp streamed_section(files) do
    items =
      Enum.map_join(files, "\n          ", fn file ->
        count = if is_integer(file.url_count), do: " (#{file.url_count} pages)", else: ""

        ~s(<li><a href="#{UrlEntry.escape_xml(file.loc)}" class="link">#{UrlEntry.escape_xml(file.filename)}.xml</a>#{count}</li>)
      end)

    """
          <div class="card mb-6" id="sitemap-streamed-files">
            <div class="card-body">
              <h2 class="card-title">More pages</h2>
              <ul class="list-disc list-inside space-y-2 mt-2">
          #{items}
              </ul>
            </div>
          </div>
    """
  end

  defp render_link(entry) do
    display_title = entry.title || entry.loc

    ~s(<li><a href="#{UrlEntry.escape_xml(entry.loc)}" class="link">#{UrlEntry.escape_xml(display_title)}</a></li>)
  end

  # The page's styles are a file (`priv/static/assets/sitemap-html.css`, served by the
  # sitemap controller), not an inline `<style>`: the page is cached and the same for
  # everyone, so it can carry no nonce, and a Content-Security-Policy with one blocks an
  # inline style.
  defp stylesheet_href do
    Routes.path("/assets/sitemap/html.css", locale: :none) <>
      "?v=#{Application.spec(:phoenix_kit, :vsn)}"
  end

  defp html_head(title) do
    """
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>#{UrlEntry.escape_xml(title)}</title>
        <link rel="stylesheet" href="#{UrlEntry.escape_xml(stylesheet_href())}">
    """
  end
end
