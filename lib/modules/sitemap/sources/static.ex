defmodule PhoenixKit.Modules.Sitemap.Sources.Static do
  @moduledoc """
  Static routes source for sitemap generation.

  Collects configurable static routes for the sitemap. Routes are configured
  through Settings and resolved via RouteResolver - NO hardcoded fallbacks.

  ## Settings

  - `sitemap_static_routes` - JSON array of route configurations
  - `sitemap_custom_urls` - JSON array of custom URL entries

  ## Route Configuration Format

  Each route in `sitemap_static_routes` can have:

      %{
        "plug" => "PhoenixKitWeb.Users.Registration",  # Module to resolve via RouteResolver
        "path" => "/custom/path",                       # OR explicit path (overrides plug)
        "priority" => 0.7,                              # Sitemap priority (0.0-1.0)
        "changefreq" => "monthly",                      # Change frequency
        "title" => "Register",                          # Display title
        "category" => "Authentication",                 # Category for grouping
        "prefixed" => true                              # Use PhoenixKit URL prefix
      }

  ## Custom URL Format

  Each entry in `sitemap_custom_urls`:

      %{
        "path" => "/about-us",
        "priority" => 0.8,
        "changefreq" => "monthly",
        "title" => "About Us",
        "category" => "Company"
      }

  ## Default Configuration

  By default, includes:
  - Homepage (/) - Priority: 0.9, daily
  - Registration page - Priority: 0.7, monthly (if route exists)
  - Login page - Priority: 0.7, monthly (if route exists)

  ## No Hardcoded Fallbacks

  If RouteResolver cannot find a route and no explicit path is configured,
  the route is skipped. This ensures sitemap only contains valid URLs.
  """

  @behaviour PhoenixKit.Modules.Sitemap.Sources.Source

  alias PhoenixKit.Modules.Sitemap.Sources.Source

  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Sitemap.DomainMode
  alias PhoenixKit.Modules.Sitemap.LocalePath
  alias PhoenixKit.Modules.Sitemap.RouteResolver
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  # Login is ALWAYS excluded from sitemap (auth pages shouldn't be indexed).
  # Registration is conditional via sitemap_include_registration setting.
  @default_static_routes [
    %{
      "path" => "/",
      "priority" => 0.9,
      "changefreq" => "daily",
      "title" => "Home",
      "category" => "Main",
      "prefixed" => false,
      # Don't add language prefix to homepage - it usually doesn't have localized route
      "skip_language_prefix" => true
    }
  ]

  @registration_route %{
    "path" => "/users/register",
    "priority" => 0.7,
    "changefreq" => "monthly",
    "title" => "Register",
    "category" => "Authentication",
    "prefixed" => true
  }

  @impl true
  def source_name, do: :static

  @impl true
  def enabled?, do: true

  @impl true
  def sitemap_filename, do: "sitemap-static"

  @doc """
  Returns the built-in default static routes (always includes the homepage).

  These apply whenever `sitemap_static_routes` is unset. Once that setting
  is saved (even as an empty list), it replaces this list entirely — so
  saving `[]` removes the homepage entry too. Exposed so the settings UI can
  pre-fill the editor with the current effective routes instead of an empty
  list that looks safe to submit as-is but isn't.
  """
  @spec default_static_routes() :: [map()]
  def default_static_routes, do: @default_static_routes

  @impl true
  def collect(opts \\ []) do
    is_default = Keyword.get(opts, :is_default_language, true)
    language = Keyword.get(opts, :language)
    # Only the domain pass asks for these: the URL built for a domain-hosted
    # language is a locale-prefixed INTERMEDIATE that `DomainMode` re-hosts
    # prefix-free onto that language's domain. It must never reach the legacy
    # set (which unmapped hosts are served verbatim), where nothing would
    # rewrite it and `https://<primary>/fr/` is usually not a real page.
    #
    # The default language never needs the lookup either: it is emitted either
    # way and keeps `skip_language_prefix` regardless.
    domain_hosted? =
      Keyword.get(opts, :domain_pass, false) and not is_default and
        domain_hosted_language?(language)

    # Static pages only generate URLs for the default language: in a
    # prefix-based install a "/de/..." static page would 404.
    #
    # A language with a domain of its own is the exception — it serves these
    # pages from that host, prefix-free, so they are real 200s. Without this
    # every non-primary domain's sitemap loses its own home page while still
    # listing its products. The prefixed URL built here is what DomainMode
    # re-hosts onto the language's domain.
    if is_default or domain_hosted? do
      base_url = Keyword.get(opts, :base_url)

      static_entries = collect_static_routes(base_url, language, is_default, domain_hosted?)
      custom_entries = collect_custom_urls(base_url, language, is_default)

      (static_entries ++ custom_entries)
      |> Enum.reject(&is_nil/1)
    else
      []
    end
  rescue
    error ->
      Source.reraise_transient(error, __STACKTRACE__)
      require Logger
      Logger.warning("Static routes sitemap source failed to collect: #{inspect(error)}")
      []
  end

  defp collect_static_routes(base_url, language, is_default, domain_hosted?) do
    get_static_routes_config()
    |> Enum.map(&build_static_entry(&1, base_url, language, is_default, domain_hosted?))
  end

  # True when `language` has a domain of its own under domain mode. Resolved
  # once per collect/1 — DomainMode reads (and validates) the host app's
  # provider on every call.
  defp domain_hosted_language?(nil), do: false

  defp domain_hosted_language?(language) do
    base = Languages.DialectMapper.extract_base(language)
    Enum.any?(DomainMode.domains(), &(&1.language == base))
  rescue
    _ -> false
  end

  defp collect_custom_urls(base_url, language, is_default) do
    get_custom_urls_config()
    |> Enum.map(&build_custom_entry(&1, base_url, language, is_default))
  end

  defp get_static_routes_config do
    base_routes =
      case Settings.get_setting("sitemap_static_routes") do
        nil ->
          @default_static_routes

        json_string when is_binary(json_string) ->
          case JSON.decode(json_string) do
            {:ok, routes} when is_list(routes) -> routes
            _ -> @default_static_routes
          end

        routes when is_list(routes) ->
          routes

        _ ->
          @default_static_routes
      end

    # Conditionally include registration page
    if include_registration?() do
      base_routes ++ [@registration_route]
    else
      base_routes
    end
  end

  defp include_registration? do
    Settings.get_boolean_setting("sitemap_include_registration", false)
  rescue
    _ -> false
  end

  defp get_custom_urls_config do
    case Settings.get_setting("sitemap_custom_urls") do
      nil ->
        []

      json_string when is_binary(json_string) ->
        case JSON.decode(json_string) do
          {:ok, urls} when is_list(urls) -> urls
          _ -> []
        end

      urls when is_list(urls) ->
        urls

      _ ->
        []
    end
  end

  defp build_static_entry(config, base_url, language, is_default, domain_hosted?) do
    path = resolve_path(config)

    if path do
      prefixed = Map.get(config, "prefixed", false)

      # `skip_language_prefix` exists because the home page usually has no
      # localized route. A language with its own domain does have one, and the
      # prefix is what tells DomainMode which host to re-file the entry under —
      # without it every language's home page collapses onto one URL.
      skip_language =
        Map.get(config, "skip_language_prefix", false) and (is_default or not domain_hosted?)

      # Canonical path without language prefix (for hreflang grouping)
      canonical_path = if prefixed, do: Routes.path(path), else: path

      # Build localized path (skip language prefix if configured)
      localized_path =
        if skip_language do
          canonical_path
        else
          build_path_with_language(canonical_path, language, is_default)
        end

      url = build_url_from_localized_path(localized_path, base_url, prefixed)

      UrlEntry.new(%{
        loc: url,
        lastmod: static_lastmod(path),
        changefreq: Map.get(config, "changefreq", "weekly"),
        priority: Map.get(config, "priority", 0.5),
        title: Map.get(config, "title", path),
        category: Map.get(config, "category", "Static"),
        source: :static,
        canonical_path: canonical_path
      })
    else
      # Route not found and no explicit path - skip
      nil
    end
  end

  defp build_custom_entry(config, base_url, language, is_default) do
    path = Map.get(config, "path")

    if path do
      # Canonical path without language prefix (for hreflang grouping)
      canonical_path = path
      localized_path = build_path_with_language(path, language, is_default)
      url = build_url_from_localized_path(localized_path, base_url, false)

      UrlEntry.new(%{
        loc: url,
        lastmod: static_lastmod(path),
        changefreq: Map.get(config, "changefreq", "weekly"),
        priority: Map.get(config, "priority", 0.5),
        title: Map.get(config, "title", path),
        category: Map.get(config, "category", "Custom"),
        source: :static,
        canonical_path: canonical_path
      })
    else
      nil
    end
  end

  # For the homepage, use the newest published-content date across all
  # publishing groups so crawlers see an honest "site was updated when its
  # newest post landed" signal. Other static pages have no content date, so
  # they carry no `lastmod` (it is optional): today's date would claim a change
  # on every build, which crawlers learn to distrust and IndexNow resubmits.
  defp static_lastmod("/") do
    alias PhoenixKit.Modules.Sitemap.Sources.Publishing

    if Code.ensure_loaded?(Publishing) and
         function_exported?(Publishing, :latest_post_date_global, 0) do
      Publishing.latest_post_date_global()
    end
  rescue
    _ -> nil
  end

  defp static_lastmod(_path), do: nil

  # Resolve path from config: explicit path OR via RouteResolver
  defp resolve_path(%{"path" => path}) when is_binary(path) and path != "" do
    path
  end

  defp resolve_path(%{"plug" => plug_string}) when is_binary(plug_string) do
    # Try to resolve module via RouteResolver
    module = String.to_existing_atom("Elixir." <> plug_string)
    RouteResolver.find_route(module)
  rescue
    # Module doesn't exist - return nil (no hardcoded fallback!)
    _ -> nil
  end

  defp resolve_path(_), do: nil

  # Build URL from already localized path
  defp build_url_from_localized_path(path, nil, _prefixed) do
    base = Settings.get_setting("site_url", "")
    normalized_base = String.trim_trailing(base, "/")
    "#{normalized_base}#{path}"
  end

  defp build_url_from_localized_path(path, base_url, _prefixed) when is_binary(base_url) do
    normalized_base = String.trim_trailing(base_url, "/")
    "#{normalized_base}#{path}"
  end

  # Adds the locale segment to `path` when applicable. Decision rules
  # live in `LocalePath.emit_prefix?/2` — see that module for the
  # canonical policy shared across all sitemap sources. Static sitemap
  # entries use the base code (no dialect suffix) for the segment.
  defp build_path_with_language(path, language, is_default) do
    if LocalePath.emit_prefix?(language, is_default) do
      "/#{Languages.DialectMapper.extract_base(language)}#{path}"
    else
      path
    end
  end
end
