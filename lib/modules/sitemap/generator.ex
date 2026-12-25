defmodule PhoenixKit.Modules.Sitemap.Generator do
  @moduledoc """
  Main sitemap generator for PhoenixKit.

  Builds a `<sitemapindex>` at `/sitemap.xml` referencing per-module sitemap
  files at `/sitemaps/sitemap-{source}.xml`, the HTML view, and (in domain mode)
  one set per mapped host, as one **generation** in the database
  (`PhoenixKit.Modules.Sitemap.Store`). The generation is published only when it
  is complete and no source failed; until then the previous one keeps being
  served. Servers serve the published generation from their own disk
  (`PhoenixKit.Modules.Sitemap.LocalStore`); a request never builds anything.

  ## Architecture

  - `/sitemap.xml` - A `<sitemapindex>` referencing per-module files (one
    `<urlset>` in flat mode)
  - `/sitemaps/sitemap-static.xml` - Static pages
  - `/sitemaps/sitemap-routes.xml` - Router discovery
  - `/sitemaps/sitemap-publishing.xml` - Publishing posts (or per-blog files)
  - `/sitemaps/sitemap-shop.xml` - Shop products (auto-split at 50k URLs or 50 MB)
  - `/sitemaps/sitemap-entities.xml` - Entities (or per-type files)
  - `/sitemap.xml?format=html` - The HTML view, built by the same run

  HTML sitemaps are rendered by `PhoenixKit.Modules.Sitemap.HtmlGenerator`.

  ## Usage

      # Build and publish every sitemap file. This walks every source and
      # language: run it from a job or a mix task, never from a request. The
      # queued way is `SchedulerWorker.regenerate_now/0`.
      {:ok, result} = Generator.generate_all(base_url: "https://example.com")

      # Render the HTML sitemap (collects from all sources)
      {:ok, html} = Generator.generate_html(base_url: "https://example.com")
  """

  require Logger

  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.Build
  alias PhoenixKit.Modules.Sitemap.Cache
  alias PhoenixKit.Modules.Sitemap.DomainMode
  alias PhoenixKit.Modules.Sitemap.HtmlGenerator
  alias PhoenixKit.Modules.Sitemap.IndexNow
  alias PhoenixKit.Modules.Sitemap.LocalStore
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Modules.Sitemap.SitemapFile
  alias PhoenixKit.Modules.Sitemap.Sources.Source
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.Routes

  @max_urls_per_file 50_000
  # sitemaps.org: at most 50 MB uncompressed per file. The margin covers the
  # declaration, the stylesheet line and the urlset tags around the entries.
  @max_bytes_per_file 50 * 1024 * 1024 - 4096
  @xml_declaration ~s(<?xml version="1.0" encoding="UTF-8"?>)
  @urlset_open ~s(<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">)
  @urlset_close "</urlset>"
  @sitemapindex_open ~s(<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">)
  @sitemapindex_close "</sitemapindex>"

  @valid_xsl_styles ["table", "minimal"]

  # The HTML views the controller can ask for: `?format=html` maps the XSL
  # style "table" to "grouped" and "minimal" to "flat".
  @html_styles ["grouped", "flat"]

  @index_name "sitemap.xml"

  # ── Main entry point ───────────────────────────────────────────────

  @doc """
  Builds every sitemap file into a new generation and publishes it.

  ## Options

  - `:base_url` - Base URL for building full URLs (required)
  - `:xsl_style` - XSL stylesheet style: "table" or "minimal" (default: "table")
  - `:xsl_enabled` - Enable XSL stylesheet reference (default: true)
  - `:allow_empty` - Publish a build with no URL even when the published one has
    some (default: false)

  ## Returns

      {:ok, %{
        index_xml: "<?xml ...sitemapindex...",
        modules: [
          %SitemapFile{filename: "sitemap-static", url_count: 3, lastmod: ~U[...]}
        ],
        total_urls: 150
      }}

  While the Crawlers module's `noindex` directive is on (and the sitemap is
  not exempted from it), the result is an empty sitemap and carries
  `reason: :no_index`, so a caller can tell "the site asked not to be
  indexed" from "the sources found nothing":

      {:ok, %{index_xml: "<?xml ...<urlset...", modules: [], total_urls: 0, reason: :no_index}}

  A normal run has no `:reason` key.

  The build is **not published**, and the previous generation keeps being
  served, when:

  - a source raised, a stream failed part-way, or a language's collection
    exited: `{:error, {:sources_failed, [source]}}`;
  - it found no URL at all while the published generation has some (and
    noindex is not the reason): `{:error, :empty_after_non_empty}`. Pass
    `allow_empty: true` when that is intended (the admin page's "Regenerate"
    does).

  When a newer build was published while this one ran, this one is dropped
  and the result carries `published: false`.
  """
  @spec generate_all(keyword()) :: {:ok, map()} | {:error, any()}
  def generate_all(opts \\ []) do
    base_url = Keyword.get(opts, :base_url)

    if is_nil(base_url) do
      {:error, :base_url_required}
    else
      case Build.start() do
        {:ok, build} -> run_build(build, base_url, opts)
        {:error, _} = error -> error
      end
    end
  end

  defp run_build(build, base_url, opts) do
    opts = Keyword.merge(opts, build: build, on_failure: Build.failure_callback(build))

    try do
      {:ok, result} = do_generate_all(build, base_url, opts)
      finish(build, result, opts)
    rescue
      error ->
        Logger.error("Sitemap: build failed: #{Exception.message(error)}")
        Store.fail_generation(build.generation, {:raised, Exception.message(error)})
        {:error, {:raised, error}}
    catch
      :exit, reason ->
        Logger.error("Sitemap: build failed: #{inspect(reason)}")
        Store.fail_generation(build.generation, {:exit, reason})
        {:error, {:exit, reason}}
    after
      Build.stop(build)
      # After a failed build as well: a site whose builds keep failing would
      # otherwise never drop its old failed generations or the blobs their
      # files left behind.
      Store.collect_garbage()
    end
  end

  # The checks a build passes before it replaces the published one.
  defp finish(build, result, opts) do
    files = Build.files(build)

    case verdict(build, result, files) do
      :ok ->
        publish(build, result, files, opts)

      {:error, reason} ->
        Logger.warning(
          "Sitemap: the new build is not published (#{inspect(reason)}); " <>
            "the previous one keeps being served"
        )

        Store.fail_generation(build.generation, reason, %{
          "failures" => Enum.map(Build.failures(build), &describe_failure/1)
        })

        {:error, reason}
    end
  end

  defp verdict(build, result, files) do
    failures = Build.failures(build)

    cond do
      failures != [] ->
        {:error, {:sources_failed, failures |> Enum.map(&elem(&1, 0)) |> Enum.uniq()}}

      missing = missing_index_files(result, files) ->
        {:error, {:index_names_missing_files, missing}}

      true ->
        :ok
    end
  end

  # Every file the default index names was written. Domain indexes are only
  # written after all their chunks were (`write_domain_files/5`).
  defp missing_index_files(%{modules: modules} = result, files) do
    if result[:mode] == :index do
      written = MapSet.new(files, &{&1.host, &1.name})

      case Enum.reject(modules, &MapSet.member?(written, {"", module_file_name(&1.filename)})) do
        [] -> nil
        missing -> Enum.map(missing, & &1.filename)
      end
    end
  end

  defp publish(build, result, files, opts) do
    hosts = files |> Enum.map(& &1.host) |> Enum.uniq()

    stats = %{
      url_count: result.total_urls,
      file_count: length(files),
      metadata: %{
        "mode" => to_string(result[:mode] || :no_index),
        "reason" => result[:reason] && to_string(result[:reason])
      }
    }

    # An empty build replaces a non-empty one only when that is intended: the
    # site asked not to be indexed, or an admin asked for it (`:allow_empty`).
    allow_empty = result[:reason] == :no_index or Keyword.get(opts, :allow_empty, false)

    case Store.publish(build.generation, hosts, stats, allow_empty: allow_empty) do
      {:ok, :published} ->
        LocalStore.broadcast_published(build.generation)
        # Before the clean-up (run_build/3's `after`): the submission compares
        # with the generation this replaced.
        IndexNow.after_publish(build.generation)
        {:ok, result |> Map.delete(:mode) |> Map.put(:generation, build.generation)}

      {:ok, :superseded} ->
        Logger.info("Sitemap: a newer build was published while this one ran; it is dropped")
        {:ok, result |> Map.delete(:mode) |> Map.put(:published, false)}

      {:error, :empty_after_non_empty} ->
        Logger.warning(
          "Sitemap: the new build found no URL while the published one has some; " <>
            "it is not published (regenerate from the admin page to publish it anyway)"
        )

        Store.fail_generation(build.generation, :empty_after_non_empty)
        {:error, :empty_after_non_empty}

      {:error, reason} ->
        Store.fail_generation(build.generation, {:publish_failed, reason})
        {:error, {:publish_failed, reason}}
    end
  end

  defp describe_failure({source, reason}) do
    %{"source" => inspect(source), "reason" => inspect(reason, limit: 10, printable_limit: 500)}
  end

  defp do_generate_all(build, base_url, opts) do
    xsl_style = Keyword.get(opts, :xsl_style, "table")
    xsl_enabled = Keyword.get(opts, :xsl_enabled, true)

    if Sitemap.flat_mode?() and streaming_sources() != [] do
      Logger.warning(
        "Sitemap: flat mode is on, but streaming source(s) #{inspect(streaming_sources())} " <>
          "cannot be written into one sorted <urlset>; generating in index mode instead"
      )
    end

    cond do
      crawlers_no_index?() and not sitemap_exempt_from_no_index?() ->
        do_generate_no_index(build, opts, xsl_style, xsl_enabled)

      flat_mode?() ->
        do_generate_flat(build, base_url, opts, get_sources(), xsl_style, xsl_enabled)

      true ->
        do_generate_index(build, base_url, opts, get_sources(), xsl_style, xsl_enabled)
    end
  end

  # When the Crawlers module's global `noindex` directive is active the site is
  # asking search engines not to index it, so we publish an empty (but valid)
  # `<urlset>` rather than advertising crawlable URLs, for both flat and index
  # modes. Note this makes `/sitemap.xml` serve a `<urlset>` (not a
  # `<sitemapindex>`) while noindex is on — an empty urlset is schema-valid and
  # harmless. The generation holds nothing else, so no per-module file is served.
  #
  # Keyed on `no_index_enabled?/0` alone (not `module_enabled?/0`) to stay in
  # lockstep with the `<meta name="robots" content="noindex">` directive host
  # layouts emit for the same setting — an empty sitemap always pairs with a
  # noindex meta, UNLESS the operator has explicitly opted the sitemap out via
  # `Crawlers.sitemap_exempt_from_no_index?/0` (see the caller in
  # `do_generate_all/3`). That second flag only ever narrows this branch —
  # it cannot fire on its own, and the meta directive itself is untouched by
  # it — so the lockstep still holds for every install that hasn't set it.
  defp do_generate_no_index(build, opts, xsl_style, xsl_enabled) do
    Logger.info(
      "Sitemap: publishing an empty sitemap (0 URLs) because the Crawlers noindex " <>
        "switch is on; turn it off, or exempt the sitemap from it, to list URLs"
    )

    xml = build_urlset_xml([], xsl_style, xsl_enabled)
    Build.put(build, "", @index_name, xml, 0)

    # Domain mode inherits noindex: an empty urlset per mapped host.
    for %{host: host} <- DomainMode.domains() do
      Build.put(build, host, @index_name, xml, 0)
    end

    for style <- @html_styles do
      {:ok, html} =
        HtmlGenerator.generate(Keyword.put(opts, :style, style), [], nil, cache: false)

      Build.put(build, "", html_file_name(style), html, 0)
    end

    {:ok, %{index_xml: xml, modules: [], total_urls: 0, reason: :no_index}}
  end

  # Defensive: never let a Crawlers lookup error break sitemap generation.
  defp crawlers_no_index? do
    Crawlers.no_index_enabled?()
  rescue
    _ -> false
  catch
    # An unreachable database RAISES on an unowned checkout but EXITS on a
    # dead pool; rescue alone leaves the exit path unguarded.
    :exit, _ -> false
  end

  # Defensive, same as crawlers_no_index?/0 above. Errs toward `false` (not
  # exempt) on lookup failure, i.e. toward the pre-existing blank-on-noindex
  # behavior rather than toward silently publishing a full sitemap.
  defp sitemap_exempt_from_no_index? do
    Crawlers.sitemap_exempt_from_no_index?()
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # Static pages (home page, and whatever else a host lists in
  # `sitemap_static_routes` / `sitemap_custom_urls`) are collected for the site
  # default language only: in a prefix install a "/fr/..." static page has no
  # localized route. A language with a domain of its own does serve them — from
  # its own host, prefix-free — so its copies are collected HERE, for the domain
  # files alone.
  #
  # Deliberately not folded into the shared collection: these entries carry a
  # locale prefix that only means something to `DomainMode.rebuild_for_domains/2`,
  # which strips it while re-hosting. In the default set (served verbatim to
  # unmapped hosts) nothing would rewrite them, and `https://<primary>/fr/` is
  # usually not a page at all.
  defp domain_static_entries(opts, base_url) do
    static = PhoenixKit.Modules.Sitemap.Sources.Static

    if static in get_sources() do
      mapped = MapSet.new(DomainMode.domains(), & &1.language)

      get_languages()
      |> Enum.reject(& &1.is_default)
      |> Enum.filter(&MapSet.member?(mapped, &1.code))
      |> Enum.flat_map(fn %{code: code} ->
        static.collect(
          Keyword.merge(opts,
            base_url: base_url,
            language: code,
            is_default_language: false,
            domain_pass: true
          )
        )
      end)
    else
      []
    end
  end

  # Multi-domain post-processing (DomainMode): one flat urlset per mapped
  # host (its language's entries, re-hosted prefix-free, cross-domain
  # alternates), split at 50k URLs / 50 MB per host. `entries` is the
  # collection the caller already holds. Inactive provider ⇒ no-op.
  defp generate_domain_sitemaps(build, entries, base_url, opts, xsl_style, xsl_enabled) do
    if DomainMode.active?() do
      per_host =
        DomainMode.rebuild_for_domains(entries ++ domain_static_entries(opts, base_url), base_url)

      if streaming_sources() != [] do
        Logger.info(
          "Sitemap: streaming sources #{inspect(streaming_sources())} are not included " <>
            "in per-domain sitemaps (domain files are built from collected lists)"
        )
      end

      for {host, host_entries} <- per_host do
        write_domain_files(build, host, host_entries, xsl_style, xsl_enabled)
      end

      Logger.info("Sitemap: Generated domain sitemaps for #{map_size(per_host)} hosts")
    end

    :ok
  end

  defp write_domain_files(build, host, entries, xsl_style, xsl_enabled) do
    case chunk_entries(entries) do
      chunks when length(chunks) > 1 ->
        written =
          chunks
          |> Enum.with_index(1)
          |> Enum.map(fn {chunk, i} ->
            filename = "sitemap-#{i}"
            write_rendered(build, host, module_file_name(filename), chunk, xsl_style, xsl_enabled)
            filename
          end)

        index_xml = build_domain_index_xml(host, written, xsl_style, xsl_enabled)
        Build.put(build, host, @index_name, index_xml, 0)

      chunks ->
        write_rendered(build, host, @index_name, List.flatten(chunks), xsl_style, xsl_enabled)
    end
  end

  defp build_domain_index_xml(host, filenames, xsl_style, xsl_enabled) do
    lastmod = DateTime.utc_now() |> DateTime.to_iso8601()

    # Same prefix handling as generate_index/4 — hosts served under a non-root
    # url_prefix must reference their chunks there too.
    prefix =
      case PhoenixKit.Config.get_url_prefix() do
        "/" -> ""
        p -> String.trim_trailing(p, "/")
      end

    entries_xml =
      Enum.map_join(filenames, "\n", fn filename ->
        "  <sitemap>\n    <loc>https://#{host}#{prefix}/sitemaps/#{filename}.xml</loc>\n    <lastmod>#{lastmod}</lastmod>\n  </sitemap>"
      end)

    [
      @xml_declaration,
      build_index_xsl_line(xsl_style, xsl_enabled),
      @sitemapindex_open,
      entries_xml,
      @sitemapindex_close
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp do_generate_index(build, base_url, opts, sources, xsl_style, xsl_enabled) do
    Logger.info("Sitemap: Generating sitemapindex from #{length(sources)} sources")

    module_infos = Enum.flat_map(sources, &generate_module(&1, opts))

    index_xml = generate_index(module_infos, base_url, xsl_style, xsl_enabled)
    Build.put(build, "", @index_name, index_xml, 0)

    # The HTML view and the domain sets are built from one collection.
    entries = collect_all_entries(opts, sources)
    generate_domain_sitemaps(build, entries, base_url, opts, xsl_style, xsl_enabled)
    build_html_views(build, entries, base_url, opts, module_infos)

    total_urls = Enum.reduce(module_infos, 0, fn info, acc -> acc + info.url_count end)

    Logger.info(
      "Sitemap: Generated #{length(module_infos)} module files, #{total_urls} total URLs"
    )

    {:ok,
     %{
       index_xml: index_xml,
       modules: module_infos,
       total_urls: total_urls,
       mode: :index
     }}
  end

  defp do_generate_flat(build, base_url, opts, sources, xsl_style, xsl_enabled) do
    Logger.info("Sitemap: Generating flat sitemap from #{length(sources)} sources")

    flat_opts = Keyword.put(opts, :force, true)
    entries = collect_all_entries(flat_opts, sources)
    xml = build_urlset_xml(entries, xsl_style, xsl_enabled)
    total_urls = length(entries)
    Build.put(build, "", @index_name, xml, total_urls)

    generate_domain_sitemaps(build, entries, base_url, opts, xsl_style, xsl_enabled)
    build_html_views(build, entries, base_url, opts, [])

    Logger.info("Sitemap: Generated flat sitemap with #{total_urls} URLs")

    {:ok,
     %{
       index_xml: xml,
       modules: [
         %SitemapFile{filename: "flat", url_count: total_urls, lastmod: UtilsDate.utc_now()}
       ],
       total_urls: total_urls,
       mode: :flat
     }}
  end

  # The HTML views `/sitemap.xml?format=html` serves, built here so a request
  # never collects anything.
  defp build_html_views(build, entries, base_url, opts, module_infos) do
    html_opts = Keyword.put(opts, :streamed_files, streamed_files(base_url, module_infos))

    # Same as `generate_html/1`: while noindex is on, the HTML view lists
    # nothing, even when the XML sitemap is exempted from it.
    entries = if crawlers_no_index?(), do: [], else: entries

    for style <- @html_styles do
      {:ok, html} =
        HtmlGenerator.generate(Keyword.put(html_opts, :style, style), entries, nil, cache: false)

      Build.put(build, "", html_file_name(style), html, length(entries))
    end

    :ok
  end

  @doc false
  # The name the HTML view of `style` is stored and served under.
  def html_file_name(style), do: "sitemap-#{style}.html"

  @doc false
  # The name a per-module file is stored and served under.
  def module_file_name(filename), do: "sitemaps/#{filename}.xml"

  @doc """
  Whether the sitemap is generated as one flat `<urlset>`.

  `PhoenixKit.Modules.Sitemap.flat_mode?/0` (Router Discovery on), unless an
  enabled source implements `stream/1`: a stream cannot be sorted and merged
  into one file, so its presence switches generation to index mode (see
  "Streaming sources" in `PhoenixKit.Modules.Sitemap.Sources.Source`).

  Calls every source's `enabled?/0`: for the build, not for a request.
  """
  @spec flat_mode?() :: boolean()
  def flat_mode? do
    Sitemap.flat_mode?() and streaming_sources() == []
  end

  # Enabled sources that implement `stream/1`.
  defp streaming_sources do
    Enum.filter(get_sources(), fn source ->
      Source.valid_source?(source) and Source.streaming?(source) and safe_enabled?(source)
    end)
  end

  # A source whose enabled?/0 raises counts as streaming here, so the build
  # takes index mode, where reading it again reports the failure; flat mode
  # would skip it without a word.
  defp safe_enabled?(source) do
    source.enabled?() == true
  rescue
    _ -> true
  catch
    :exit, _ -> true
  end

  # ── Per-module generation ──────────────────────────────────────────

  @doc """
  Generates sitemap file(s) for a single source module.

  Writes into the build in `opts[:build]` (a `PhoenixKit.Modules.Sitemap.Build`);
  without one the files go to a throw-away in-memory build. Returns a list of
  `%SitemapFile{}` structs (one per file generated). Empty sources produce no
  files and return []. A source that fails is reported to the build (so the run
  is not published) and returns [].
  """
  @spec generate_module(module(), keyword()) :: [SitemapFile.t()]
  def generate_module(source_module, opts \\ []) do
    case Keyword.get(opts, :build) do
      %Build{} ->
        do_generate_module_guarded(source_module, opts)

      nil ->
        build = Build.memory()

        try do
          do_generate_module_guarded(
            source_module,
            Keyword.merge(opts, build: build, on_failure: Build.failure_callback(build))
          )
        after
          Build.stop(build)
        end
    end
  end

  defp do_generate_module_guarded(source_module, opts) do
    if Source.valid_source?(source_module) and source_module.enabled?() do
      do_generate_module(source_module, opts)
    else
      []
    end
  rescue
    error ->
      Logger.warning(
        "Sitemap: Failed to generate module #{inspect(source_module)}: #{inspect(error)}"
      )

      report_failure(opts, source_module, error)
      []
  catch
    :exit, reason ->
      Logger.warning(
        "Sitemap: Failed to generate module #{inspect(source_module)}: #{inspect(reason)}"
      )

      report_failure(opts, source_module, {:exit, reason})
      []
  end

  defp report_failure(opts, source, reason) do
    case Keyword.get(opts, :on_failure) do
      fun when is_function(fun, 2) -> fun.(source, reason)
      _ -> :ok
    end
  end

  defp do_generate_module(source_module, opts) do
    xsl_style = Keyword.get(opts, :xsl_style, "table")
    xsl_enabled = Keyword.get(opts, :xsl_enabled, true)
    base_filename = Source.get_sitemap_filename(source_module)

    # Check for sub-sitemaps (per-group splitting)
    case Source.get_sub_sitemaps(source_module, opts) do
      nil ->
        if Source.streaming?(source_module) do
          # Read lazily, chunk by chunk — never the whole source in memory
          source_module
          |> stream_source_entries(opts)
          |> write_streamed_module_files(source_module, base_filename, opts)
        else
          # Single file: collect all entries for this source
          entries = collect_source_entries(source_module, opts)
          write_module_files(entries, base_filename, xsl_style, xsl_enabled, opts)
        end

      sub_maps when is_list(sub_maps) ->
        # Per-group files; a group whose entries are not a list is streamed.
        # Every group's own file is protected from the others' chunk names: a
        # group `news`'s numbered shape `news-\d+` is also the bare name of a
        # group `news-2`, which a de-duplicated slug often is.
        groups = Enum.map(sub_maps, fn {group_name, _} -> "#{base_filename}-#{group_name}" end)
        opts = Keyword.put(opts, :protected, groups)

        Enum.flat_map(sub_maps, fn
          {group_name, entries} when is_list(entries) ->
            filename = "#{base_filename}-#{group_name}"
            write_module_files(entries, filename, xsl_style, xsl_enabled, opts)

          {group_name, entries} ->
            filename = "#{base_filename}-#{group_name}"
            write_streamed_module_files(entries, source_module, filename, opts)
        end)
    end
  end

  # The source's entries as one lazy stream: one `stream/1` call per enabled
  # language (with the same language opts `collect/1` gets), concatenated.
  # Nothing is grouped across languages — a streamed entry carries its own
  # alternates.
  defp stream_source_entries(source_module, opts) do
    languages = get_languages()

    per_language_opts =
      if length(languages) > 1 do
        Enum.map(languages, &language_opts(opts, &1, languages))
      else
        [opts]
      end

    Stream.flat_map(per_language_opts, fn language_opts ->
      case Source.safe_stream(source_module, language_opts) do
        {:ok, stream} -> stream
        :skip -> []
      end
    end)
  end

  # Writes a stream as numbered files of at most @max_urls_per_file entries
  # (and @max_bytes_per_file bytes), one chunk at a time, inside the source's
  # repo transaction (Repo.stream needs one open while it is read). Each chunk
  # goes to the build as soon as it is complete, so memory holds at most two
  # chunks: the one waiting to be written and the next, which decides whether
  # the first is `filename` (only chunk) or `filename-1` (one of several).
  #
  # A failure while reading is reported to the build, which is then not
  # published: a partial source never replaces a complete one.
  defp write_streamed_module_files(enumerable, source_module, filename, opts) do
    write = fn -> write_module_chunks(enumerable, filename, opts) end
    infos = in_stream_transaction(Source.stream_repo(source_module), write)

    Logger.debug(
      "Sitemap: Streamed #{Enum.reduce(infos, 0, &(&1.url_count + &2))} entries " <>
        "from #{inspect(source_module)} into #{length(infos)} file(s)"
    )

    infos
  rescue
    error -> streamed_failure(source_module, filename, error, opts)
  catch
    :exit, reason -> streamed_failure(source_module, filename, {:exit, reason}, opts)
  end

  defp in_stream_transaction(nil, fun), do: fun.()

  defp in_stream_transaction(repo, fun) do
    {:ok, result} = repo.transaction(fun, timeout: :infinity)
    result
  end

  defp streamed_failure(source_module, filename, reason, opts) do
    Logger.warning(
      "Sitemap: Streaming source #{inspect(source_module)} failed while writing " <>
        "#{filename}.xml: #{inspect(reason)} — this build will not be published"
    )

    report_failure(opts, source_module, reason)
    []
  end

  # A collected source: the same files a stream of the same entries gets.
  defp write_module_files([], _filename, _xsl_style, _xsl_enabled, _opts), do: []

  defp write_module_files(entries, filename, xsl_style, xsl_enabled, opts) do
    opts = Keyword.merge(opts, xsl_style: xsl_style, xsl_enabled: xsl_enabled)
    write_module_chunks(entries, filename, opts)
  end

  defp write_module_chunks(enumerable, filename, opts) do
    build = Keyword.fetch!(opts, :build)
    xsl_style = Keyword.get(opts, :xsl_style, "table")
    xsl_enabled = Keyword.get(opts, :xsl_enabled, true)
    reserved = reserved_filenames(Keyword.get(opts, :protected, []))

    write = fn chunk, name ->
      write_module_chunk(build, chunk, name, xsl_style, xsl_enabled)
    end

    {last, count, infos} =
      enumerable
      |> chunk_rendered()
      |> Enum.reduce({nil, 0, []}, fn chunk, {pending, index, infos} ->
        infos =
          if pending,
            do: [write.(pending, chunk_filename(filename, index, reserved)) | infos],
            else: infos

        {Enum.uniq_by(chunk, &elem(&1, 0).loc), index + 1, infos}
      end)

    case {last, count} do
      {nil, _} ->
        []

      {chunk, 1} ->
        [write.(chunk, filename)]

      {chunk, index} ->
        Enum.reverse([write.(chunk, chunk_filename(filename, index, reserved)) | infos])
    end
  end

  defp write_module_chunk(build, chunk, filename, xsl_style, xsl_enabled) do
    write_rendered(build, "", module_file_name(filename), chunk, xsl_style, xsl_enabled)

    entries = Enum.map(chunk, &elem(&1, 0))

    %SitemapFile{
      filename: filename,
      url_count: length(entries),
      lastmod: latest_lastmod(entries)
    }
  end

  # Writes one `<urlset>` of already-rendered `{entry, xml}` pairs.
  defp write_rendered(build, host, name, chunk, xsl_style, xsl_enabled) do
    xml = urlset_iodata(Enum.map(chunk, &elem(&1, 1)), xsl_style, xsl_enabled)
    Build.put(build, host, name, xml, length(chunk))
  end

  # Entries as `{entry, xml}` chunks of at most @max_urls_per_file entries and
  # @max_bytes_per_file bytes of XML, rendered as they are read (a stream stays
  # lazy: one chunk is in memory at a time).
  @doc false
  def chunk_rendered(enumerable, max_urls \\ @max_urls_per_file, max_bytes \\ @max_bytes_per_file) do
    enumerable
    |> Stream.map(fn entry -> {entry, UrlEntry.to_xml(entry)} end)
    |> Stream.chunk_while(
      {[], 0, 0},
      fn {_entry, xml} = pair, {acc, count, bytes} ->
        size = byte_size(xml) + 1

        if count > 0 and (count >= max_urls or bytes + size > max_bytes) do
          {:cont, Enum.reverse(acc), {[pair], 1, size}}
        else
          {:cont, {[pair | acc], count + 1, bytes + size}}
        end
      end,
      fn
        {[], _, _} -> {:cont, {[], 0, 0}}
        {acc, _, _} -> {:cont, Enum.reverse(acc), {[], 0, 0}}
      end
    )
  end

  defp chunk_entries(entries), do: entries |> chunk_rendered() |> Enum.to_list()

  # Bare names this run must not reuse as a chunk: the other groups of this
  # source, and every other source's own file. `blog`'s second chunk is
  # `blog-2`, which is also the group a de-duplicated slug names `blog-2`.
  defp reserved_filenames(protected) do
    protected
    |> MapSet.new()
    |> MapSet.union(known_source_filenames())
  end

  @doc false
  # The first `filename-<index>` that nobody else owns. A taken one
  # (`filename-2` is a sibling) becomes `filename-2x1`, distinct from that sibling’s own chunks.
  def chunk_filename(filename, index, %MapSet{} = reserved)
      when is_binary(filename) and is_integer(index) and index > 0 do
    Enum.find_value(0..MapSet.size(reserved), fn extra ->
      candidate =
        if extra == 0,
          do: "#{filename}-#{index}",
          else: "#{filename}-#{index}x#{extra}"

      if MapSet.member?(reserved, candidate), do: nil, else: candidate
    end)
  end

  # The base filename of every configured source; one whose callbacks raise
  # names nothing.
  defp known_source_filenames do
    get_sources()
    |> Enum.flat_map(&source_filename/1)
    |> MapSet.new()
  end

  defp source_filename(source) do
    if Source.valid_source?(source), do: [Source.get_sitemap_filename(source)], else: []
  rescue
    _ -> []
  end

  # Collect entries for a single source using multilingual collection
  defp collect_source_entries(source_module, opts) do
    languages = get_languages()
    multilingual_enabled = length(languages) > 1

    if multilingual_enabled do
      collect_multilingual_entries(opts, [source_module], languages)
    else
      collect_single_language_entries(opts, [source_module])
    end
  end

  # ── Sitemapindex generation ────────────────────────────────────────

  @doc """
  Builds `<sitemapindex>` XML from a list of `%SitemapFile{}` structs.
  """
  @spec generate_index([SitemapFile.t()], String.t(), String.t(), boolean()) :: String.t()
  def generate_index(module_infos, base_url, xsl_style \\ "table", xsl_enabled \\ true) do
    xsl_line = build_index_xsl_line(xsl_style, xsl_enabled)
    normalized_base = String.trim_trailing(base_url, "/")
    prefix = PhoenixKit.Config.get_url_prefix()
    normalized_prefix = if prefix == "/", do: "", else: prefix

    sitemap_entries =
      module_infos
      |> Enum.map(fn info ->
        loc = "#{normalized_base}#{normalized_prefix}/sitemaps/#{info.filename}.xml"
        lastmod_str = format_lastmod(info.lastmod)

        """
          <sitemap>
            <loc>#{UrlEntry.escape_xml(loc)}</loc>
            <lastmod>#{lastmod_str}</lastmod>
          </sitemap>
        """
      end)

    [
      @xml_declaration,
      xsl_line,
      @sitemapindex_open,
      Enum.join(sitemap_entries, "\n"),
      @sitemapindex_close
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  # ── Backward-compatible public API ─────────────────────────────────

  @doc """
  Builds and publishes the sitemap (`generate_all/1`) and returns the index XML.

  Kept for backward compatibility.
  """
  @spec generate_xml(keyword()) ::
          {:ok, String.t()} | {:ok, String.t(), [map()]} | {:error, any()}
  def generate_xml(opts \\ []) do
    base_url = Keyword.get(opts, :base_url)

    if is_nil(base_url) do
      {:error, :base_url_required}
    else
      case generate_all(opts) do
        {:ok, %{index_xml: xml, modules: modules}} ->
          {:ok, xml, modules}

        {:error, _} = error ->
          error
      end
    end
  end

  @doc """
  Renders the HTML sitemap from all enabled sources.

  Collects every source, so it is for jobs and tools: `/sitemap.xml?format=html`
  serves the view the last build stored. Delegates to
  `PhoenixKit.Modules.Sitemap.HtmlGenerator`. The page links to a stylesheet the
  sitemap controller serves (`<prefix>/assets/sitemap/html.css`); it carries no
  inline style.

  ## Options

  - `:base_url` - Base URL for building full URLs (required)
  - `:style` - Display style: "hierarchical", "grouped", or "flat" (default: "hierarchical")
  - `:cache` - Enable/disable caching (default: true)
  - `:title` - Page title (default: "Sitemap")
  """
  @spec generate_html(keyword()) :: {:ok, String.t()} | {:error, any()}
  def generate_html(opts \\ []) do
    base_url = Keyword.get(opts, :base_url)
    style = Keyword.get(opts, :style, "hierarchical")
    cache_enabled = Keyword.get(opts, :cache, true)

    cond do
      !base_url ->
        {:error, :base_url_required}

      style not in ["hierarchical", "grouped", "flat"] ->
        {:error, :invalid_style}

      crawlers_no_index?() ->
        # noindex active: never advertise URLs and never serve a stale cached
        # HTML sitemap — render an empty one, bypassing the cache.
        HtmlGenerator.generate(opts, [], :"html_#{style}", cache: false)

      true ->
        cache_key = :"html_#{style}"
        html_opts = Keyword.put(opts, :streamed_files, streamed_files(base_url, nil))

        if cache_enabled do
          case Cache.get(cache_key) do
            {:ok, cached} ->
              Logger.debug("Sitemap: Using cached HTML sitemap (#{style})")
              {:ok, cached}

            :error ->
              entries = collect_all_entries(opts)
              HtmlGenerator.generate(html_opts, entries, cache_key)
          end
        else
          entries = collect_all_entries(opts)
          HtmlGenerator.generate(html_opts, entries, cache_key, cache: false)
        end
    end
  end

  # A streaming source is never listed URL by URL in the HTML sitemap (that
  # would materialise it); the page links its XML files instead, with their
  # URL counts: from this run's files when there are any, otherwise from the
  # stats of the last published run.
  defp streamed_files(base_url, module_infos) do
    case Enum.map(streaming_sources(), &Source.get_sitemap_filename/1) do
      [] ->
        []

      bases ->
        normalized_base = String.trim_trailing(base_url, "/")
        prefix = PhoenixKit.Config.get_url_prefix()
        normalized_prefix = if prefix == "/", do: "", else: prefix

        for {filename, url_count} <- file_counts(module_infos),
            is_binary(filename),
            Enum.any?(bases, &(filename == &1 or String.starts_with?(filename, &1 <> "-"))) do
          %{
            filename: filename,
            url_count: url_count,
            loc: "#{normalized_base}#{normalized_prefix}/sitemaps/#{filename}.xml"
          }
        end
        |> Enum.sort_by(& &1.filename)
    end
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  defp file_counts(nil) do
    for %{"filename" => filename} = stat <- Sitemap.get_module_stats(),
        do: {filename, stat["url_count"]}
  end

  defp file_counts(module_infos), do: Enum.map(module_infos, &{&1.filename, &1.url_count})

  @doc """
  Collects URL entries from all enabled sources.

  Streaming sources (`stream/1`) are not collected here — see
  `PhoenixKit.Modules.Sitemap.Sources.Source.safe_collect/2`.

  When the Languages module is enabled, automatically collects entries for all
  enabled languages and adds hreflang alternate links.
  """
  @spec collect_all_entries(keyword(), [module()]) :: [UrlEntry.t()]
  def collect_all_entries(opts \\ [], sources \\ get_sources()) do
    languages = get_languages()
    multilingual_enabled = length(languages) > 1

    Logger.debug(
      "Sitemap: Collecting entries from #{length(sources)} sources, " <>
        "languages: #{inspect(Enum.map(languages, & &1.code))}, multilingual: #{multilingual_enabled}"
    )

    if multilingual_enabled do
      collect_multilingual_entries(opts, sources, languages)
    else
      collect_single_language_entries(opts, sources)
    end
  end

  @doc """
  Clears the in-memory caches and queues a rebuild.

  Nothing served is deleted: the published sitemap stays until the rebuild
  replaces it.
  """
  @spec invalidate_cache() :: :ok
  def invalidate_cache do
    Logger.debug("Sitemap: Invalidating cache")
    Cache.invalidate()
  end

  @doc """
  Clears the in-memory caches and queues a rebuild, returning the job.
  """
  @spec invalidate_and_regenerate() :: {:ok, Oban.Job.t()} | {:error, term()}
  def invalidate_and_regenerate do
    Logger.info("Sitemap: Invalidating cache and triggering regeneration")
    Cache.clear()
    SchedulerWorker.regenerate_now()
  end

  @doc """
  Gets a specific sitemap part by index (1-based).

  Legacy function for backward compatibility with old numbered sitemap parts.
  """
  @spec get_sitemap_part(integer()) :: {:ok, String.t()} | {:error, :not_found}
  def get_sitemap_part(index) when is_integer(index) and index > 0 do
    case Cache.get(:parts) do
      {:ok, parts} when is_list(parts) ->
        case Enum.find(parts, fn part -> part.index == index end) do
          nil -> {:error, :not_found}
          %{xml: xml} -> {:ok, xml}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def get_sitemap_part(_), do: {:error, :not_found}

  # ── Internal: source list ──────────────────────────────────────────

  @doc false
  def get_sources do
    config = Application.get_env(:phoenix_kit, :sitemap, [])

    # `:sources` REPLACES the kit's default list; `:extra_sources` is added to
    # whichever base is in force, so a host that only wants one more source
    # does not have to restate (and later keep in step with) the defaults:
    #
    #     config :phoenix_kit, sitemap: [extra_sources: [MyAppWeb.SitemapSource]]
    base_sources =
      Keyword.get(config, :sources, default_sources()) ++
        Keyword.get(config, :extra_sources, [])

    # Append sitemap sources contributed by external modules (e.g. Entities)
    # via the PhoenixKit.Module `sitemap_sources/0` callback. Deduplicated so
    # a module already listed in host config / defaults isn't run twice.
    #
    # Semantics note: a host `config :phoenix_kit, sitemap: [sources: [...]]`
    # is now a BASE list that module-contributed sources EXTEND — it no longer
    # fully replaces them. A host that intentionally pruned `:sources` will
    # still get an opted-in module's source appended. Only sources from
    # *enabled* modules are appended (see `all_sitemap_sources/0`), so a disabled
    # module emits nothing even in flat mode (where collection is forced and the
    # per-source `enabled?/0` is bypassed). In index mode the source's own
    # `enabled?/0` is still honored as a secondary gate (see `generate_module/2`).
    (base_sources ++ module_sitemap_sources())
    |> Enum.uniq()
  end

  defp module_sitemap_sources do
    PhoenixKit.ModuleRegistry.all_sitemap_sources()
  rescue
    _ -> []
  end

  defp default_sources do
    [
      PhoenixKit.Modules.Sitemap.Sources.RouterDiscovery,
      PhoenixKit.Modules.Sitemap.Sources.Static,
      PhoenixKit.Modules.Sitemap.Sources.Publishing,
      PhoenixKit.Modules.Sitemap.Sources.Posts,
      PhoenixKit.Modules.Sitemap.Sources.Shop
    ]
  end

  # ── Internal: entry collection ─────────────────────────────────────

  defp collect_single_language_entries(opts, sources) do
    sources
    |> Enum.flat_map(fn source_module ->
      entries = Source.safe_collect(source_module, opts)
      Logger.debug("Sitemap: Collected #{length(entries)} entries from #{inspect(source_module)}")
      entries
    end)
    |> UrlEntry.dedupe_by_loc()
    |> Enum.sort_by(& &1.loc)
  end

  defp collect_multilingual_entries(opts, sources, languages) do
    base_url = Keyword.get(opts, :base_url)

    entries_by_language =
      languages
      |> Task.async_stream(
        fn lang ->
          language_opts = language_opts(opts, lang, languages)

          entries =
            sources
            |> Enum.flat_map(fn source_module ->
              Source.safe_collect(source_module, language_opts)
            end)

          {lang.code, entries}
        end,
        ordered: false,
        max_concurrency: System.schedulers_online() * 2,
        timeout: 60_000
      )
      |> Enum.reduce(%{}, fn
        {:ok, {lang_code, entries}}, acc ->
          Map.put(acc, lang_code, entries)

        {:exit, reason}, acc ->
          # A language that is missing would publish a sitemap without it.
          Logger.warning("Sitemap: Language collection failed: #{inspect(reason)}")
          report_failure(opts, {:language_collection, sources}, {:exit, reason})
          acc
      end)

    # A source is called once per language and should return only that
    # language's entries. One that ignores `:language` (written while
    # Languages was off) returns everything on every call, so the same `loc`
    # arrives once per language; collapsed here, or every alternate below
    # would be listed once per language too.
    all_entries =
      entries_by_language
      |> Enum.flat_map(fn {_lang, entries} -> entries end)
      |> UrlEntry.dedupe_by_loc()

    non_default_codes =
      languages
      |> Enum.reject(& &1.is_default)
      |> Enum.map(& &1.code)

    alternates_by_canonical =
      all_entries
      |> Enum.filter(& &1.canonical_path)
      |> Enum.group_by(& &1.canonical_path)
      |> Enum.map(fn {canonical_path, entries} ->
        default_entry =
          Enum.find(entries, fn e ->
            # Case-insensitive: enabled codes are stored BCP-47 ("en-GB")
            # while sibling-dialect URLs render lowercase ("/en-gb/…") — a
            # case-sensitive contains? let a sibling entry pass as the
            # default and claim x-default.
            loc_down = String.downcase(e.loc)

            not Enum.any?(non_default_codes, fn code ->
              String.contains?(loc_down, "/#{String.downcase(code)}/")
            end)
          end) || List.first(entries)

        alternates =
          entries
          |> Enum.map(fn entry ->
            lang_code = extract_language_from_entry(entry, base_url)
            %{hreflang: lang_code, href: entry.loc}
          end)
          |> Enum.uniq()

        alternates =
          if default_entry do
            alternates ++ [%{hreflang: "x-default", href: default_entry.loc}]
          else
            alternates
          end

        {canonical_path, alternates}
      end)
      |> Map.new()

    all_entries
    |> Enum.map(fn entry ->
      if entry.canonical_path do
        alternates = Map.get(alternates_by_canonical, entry.canonical_path, [])
        %{entry | alternates: alternates}
      else
        entry
      end
    end)
    |> UrlEntry.dedupe_by_loc()
    |> Enum.sort_by(& &1.loc)
  end

  defp language_opts(opts, lang, languages) do
    opts ++
      [
        language: lang.code,
        is_default_language: lang.is_default,
        all_languages: Enum.map(languages, & &1.code)
      ]
  end

  defp extract_language_from_entry(entry, base_url) do
    path =
      if base_url do
        String.replace(entry.loc, base_url, "")
      else
        entry.loc
      end

    case Regex.run(~r/^\/([a-z]{2,3}(?:-[A-Za-z]{2,4})?)(?:\/|$)/, path) do
      [_, lang] -> lang
      _ -> Routes.get_default_admin_locale()
    end
  end

  # ── Internal: XML building ─────────────────────────────────────────

  defp build_urlset_xml(entries, xsl_style, xsl_enabled) do
    entries
    |> Enum.map(&UrlEntry.to_xml/1)
    |> urlset_iodata(xsl_style, xsl_enabled)
    |> IO.iodata_to_binary()
  end

  defp urlset_iodata(xml_urls, xsl_style, xsl_enabled) do
    [
      @xml_declaration,
      build_xsl_line(xsl_style, xsl_enabled),
      @urlset_open,
      xml_urls,
      @urlset_close
    ]
    |> Enum.reject(&(&1 == "" or &1 == []))
    |> Enum.map(fn
      list when is_list(list) -> Enum.intersperse(list, "\n")
      part -> part
    end)
    |> Enum.intersperse("\n")
  end

  defp build_xsl_line(xsl_style, true) when xsl_style in @valid_xsl_styles do
    prefix = PhoenixKit.Config.get_url_prefix()
    normalized_prefix = if prefix == "/", do: "", else: prefix

    # The prefix is configured text, so the href is XML-escaped for the attribute it lands in.
    ~s(<?xml-stylesheet type="text/xsl" href="#{UrlEntry.escape_xml(normalized_prefix)}/assets/sitemap/#{xsl_style}?v=#{stylesheet_version("sitemap", xsl_style)}"?>)
  end

  defp build_xsl_line(_, _), do: ""

  defp build_index_xsl_line(xsl_style, true) when xsl_style in @valid_xsl_styles do
    prefix = PhoenixKit.Config.get_url_prefix()
    normalized_prefix = if prefix == "/", do: "", else: prefix

    # The prefix is configured text, so the href is XML-escaped for the attribute it lands in.
    ~s(<?xml-stylesheet type="text/xsl" href="#{UrlEntry.escape_xml(normalized_prefix)}/assets/sitemap-index/#{xsl_style}?v=#{stylesheet_version("sitemap-index", xsl_style)}"?>)
  end

  defp build_index_xsl_line(_, _), do: ""

  @doc false
  # The stylesheet's own content hash: the link changes when the stylesheet
  # does, and not on every build (a timestamp here changed every file's bytes
  # daily, so crawlers fetched everything again and nothing could be carried
  # forward).
  def stylesheet_version(dir, style) do
    key = {__MODULE__, :stylesheet_version, dir, style}

    case :persistent_term.get(key, nil) do
      nil ->
        version =
          case File.read(
                 Application.app_dir(:phoenix_kit, "priv/static/assets/#{dir}-#{style}.xsl")
               ) do
            # The XSL links its CSS with the kit's version, so that goes in too.
            {:ok, bytes} ->
              [bytes, to_string(Application.spec(:phoenix_kit, :vsn))]
              |> Store.content_hash()
              |> binary_part(0, 12)

            {:error, _} ->
              "0"
          end

        :persistent_term.put(key, version)
        version

      version ->
        version
    end
  end

  # ── Internal: helpers ──────────────────────────────────────────────

  defp get_languages do
    if Languages.enabled?() do
      case Languages.get_enabled_languages() do
        languages when is_list(languages) and languages != [] ->
          languages
          |> Enum.map(fn lang ->
            %{
              code: Languages.DialectMapper.extract_base(lang.code || "en"),
              is_default: lang.is_default
            }
          end)

        _ ->
          [%{code: "en", is_default: true}]
      end
    else
      [%{code: "en", is_default: true}]
    end
  rescue
    _ -> [%{code: "en", is_default: true}]
  end

  defp latest_lastmod(entries) do
    entries
    |> Enum.map(& &1.lastmod)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> UtilsDate.utc_now()
      dates -> dates |> Enum.map(&normalize_to_datetime/1) |> Enum.max(DateTime)
    end
  end

  defp format_lastmod(nil), do: UtilsDate.utc_now() |> DateTime.to_iso8601()
  defp format_lastmod(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp format_lastmod(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt)
  defp format_lastmod(%Date{} = d), do: Date.to_iso8601(d)
  defp format_lastmod(_), do: UtilsDate.utc_now() |> DateTime.to_iso8601()

  defp normalize_to_datetime(%DateTime{} = dt), do: dt

  defp normalize_to_datetime(%NaiveDateTime{} = ndt) do
    DateTime.from_naive!(ndt, "Etc/UTC")
  end

  defp normalize_to_datetime(%Date{} = d) do
    DateTime.new!(d, ~T[00:00:00], "Etc/UTC")
  end

  defp normalize_to_datetime(_), do: UtilsDate.utc_now()
end
