defmodule PhoenixKit.Modules.Sitemap.Generator do
  @moduledoc """
  Main sitemap generator for PhoenixKit.

  Generates a `<sitemapindex>` at `/sitemap.xml` referencing per-module
  sitemap files at `/sitemaps/sitemap-{source}.xml`.

  ## Architecture

  - `/sitemap.xml` - Always a `<sitemapindex>` referencing per-module files
  - `/sitemaps/sitemap-static.xml` - Static pages
  - `/sitemaps/sitemap-routes.xml` - Router discovery
  - `/sitemaps/sitemap-publishing.xml` - Publishing posts (or per-blog files)
  - `/sitemaps/sitemap-shop.xml` - Shop products (auto-split at 50k)
  - `/sitemaps/sitemap-entities.xml` - Entities (or per-type files)

  HTML sitemaps are rendered by `PhoenixKit.Modules.Sitemap.HtmlGenerator`.

  ## Usage

      # Generate all sitemaps (index + per-module files)
      {:ok, result} = Generator.generate_all(base_url: "https://example.com")

      # Generate HTML sitemap (collects from all sources)
      {:ok, html} = Generator.generate_html(base_url: "https://example.com")

      # Backward compatible: generate_xml returns the sitemapindex
      {:ok, xml} = Generator.generate_xml(base_url: "https://example.com")
  """

  require Logger

  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.Cache
  alias PhoenixKit.Modules.Sitemap.DomainMode
  alias PhoenixKit.Modules.Sitemap.FileStorage
  alias PhoenixKit.Modules.Sitemap.HtmlGenerator
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Modules.Sitemap.SitemapFile
  alias PhoenixKit.Modules.Sitemap.Sources.Source
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.Routes

  @max_urls_per_file 50_000
  @xml_declaration ~s(<?xml version="1.0" encoding="UTF-8"?>)
  @urlset_open ~s(<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">)
  @urlset_close "</urlset>"
  @sitemapindex_open ~s(<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">)
  @sitemapindex_close "</sitemapindex>"

  @valid_xsl_styles ["table", "minimal"]

  # ── Main entry point ───────────────────────────────────────────────

  @doc """
  Generates all sitemaps: per-module files and the sitemapindex.

  ## Options

  - `:base_url` - Base URL for building full URLs (required)
  - `:xsl_style` - XSL stylesheet style: "table" or "minimal" (default: "table")
  - `:xsl_enabled` - Enable XSL stylesheet reference (default: true)

  ## Returns

      {:ok, %{
        index_xml: "<?xml ...sitemapindex...",
        modules: [
          %{filename: "sitemap-static", url_count: 3, lastmod: ~U[...]}
        ],
        total_urls: 150
      }}

  While the Crawlers module's `noindex` directive is on (and the sitemap is
  not exempted from it), the result is an empty sitemap and carries
  `reason: :no_index`, so a caller can tell "the site asked not to be
  indexed" from "the sources found nothing":

      {:ok, %{index_xml: "<?xml ...<urlset...", modules: [], total_urls: 0, reason: :no_index}}

  A normal run has no `:reason` key.
  """
  @spec generate_all(keyword()) :: {:ok, map()} | {:error, any()}
  def generate_all(opts \\ []) do
    base_url = Keyword.get(opts, :base_url)

    if is_nil(base_url) do
      {:error, :base_url_required}
    else
      do_generate_all(base_url, opts)
    end
  end

  defp do_generate_all(base_url, opts) do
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
        do_generate_no_index(xsl_style, xsl_enabled)

      flat_mode?() ->
        do_generate_flat(base_url, opts, get_sources(), xsl_style, xsl_enabled)

      true ->
        do_generate_index(base_url, opts, get_sources(), xsl_style, xsl_enabled)
    end
  end

  # When the Crawlers module's global `noindex` directive is active the site is
  # asking search engines not to index it, so we publish an empty (but valid)
  # `<urlset>` rather than advertising crawlable URLs, for both flat and index
  # modes. Note this makes `/sitemap.xml` serve a `<urlset>` (not a
  # `<sitemapindex>`) while noindex is on — an empty urlset is schema-valid and
  # harmless. Any leftover per-module files are removed.
  #
  # Keyed on `no_index_enabled?/0` alone (not `module_enabled?/0`) to stay in
  # lockstep with the `<meta name="robots" content="noindex">` directive host
  # layouts emit for the same setting — an empty sitemap always pairs with a
  # noindex meta, UNLESS the operator has explicitly opted the sitemap out via
  # `Crawlers.sitemap_exempt_from_no_index?/0` (see the caller in
  # `do_generate_all/2`). That second flag only ever narrows this branch —
  # it cannot fire on its own, and the meta directive itself is untouched by
  # it — so the lockstep still holds for every install that hasn't set it.
  defp do_generate_no_index(xsl_style, xsl_enabled) do
    Logger.info(
      "Sitemap: publishing an empty sitemap (0 URLs) because the Crawlers noindex " <>
        "switch is on; turn it off, or exempt the sitemap from it, to list URLs"
    )

    xml = build_urlset_xml([], xsl_style, xsl_enabled)
    FileStorage.save_index(xml)
    FileStorage.delete_all_modules()

    # Domain mode inherits noindex: an empty urlset per mapped host, so
    # previously-generated real-URL files stop being served the moment
    # noindex flips on (mirrors delete_all_modules for the legacy set).
    for %{host: host} <- DomainMode.domains() do
      # The empty urlset replaces the previous document. Numbered chunks from
      # a larger run are the same host's files and would keep serving the old
      # URLs, so they go with it.
      if FileStorage.write_domain_sitemap(host, "sitemap", xml) == :ok do
        drop_other_domain_files(host, ["sitemap"])
      end
    end

    cleanup_stale_domain_dirs()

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
  # which strips it while re-hosting. In the legacy set (served verbatim to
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
  # alternates), with the 50k splitter per host. `entries` may be passed in
  # (flat mode reuses its collection) or nil (index mode — collected here).
  # Inactive provider ⇒ no-op; stale host dirs are always cleaned up.
  defp generate_domain_sitemaps(entries, base_url, opts, xsl_style, xsl_enabled) do
    if DomainMode.active?() do
      # Index mode re-collects here (flat mode passes its entries through).
      # Accepted trade-off: one extra collection pass per scheduled/on-demand
      # generation, in exchange for zero restructuring of the per-module
      # legacy path. Content changing between the two passes within one run
      # can skew module stats vs domain files until the next generation.
      #
      # Deliberately NOT `force: true` here: index mode's own per-module
      # files honor each source's `enabled?/0` (see `generate_module/2`),
      # and domain files must match that guarantee. Flat mode's pre-existing
      # force-collect (a documented, separate trade-off) only reaches this
      # function via the already-collected `entries` argument, so it is
      # untouched by this line — forcing it here would additionally leak
      # disabled-module URLs into index mode, which never leaked before.
      entries = entries || collect_all_entries(opts, get_sources())

      per_host =
        DomainMode.rebuild_for_domains(entries ++ domain_static_entries(opts, base_url), base_url)

      if streaming_sources() != [] do
        Logger.info(
          "Sitemap: streaming sources #{inspect(streaming_sources())} are not included " <>
            "in per-domain sitemaps (domain files are built from collected lists)"
        )
      end

      for {host, host_entries} <- per_host do
        write_domain_files(host, host_entries, xsl_style, xsl_enabled)
      end

      Logger.info("Sitemap: Generated domain sitemaps for #{map_size(per_host)} hosts")
    end

    cleanup_stale_domain_dirs()
    :ok
  end

  defp write_domain_files(host, entries, xsl_style, xsl_enabled) do
    if length(entries) > @max_urls_per_file do
      write_domain_chunks(host, entries, xsl_style, xsl_enabled)
    else
      xml = build_urlset_xml(entries, xsl_style, xsl_enabled)
      # A failed write leaves the previous document. Deleting its chunks
      # then would drop URLs the old index still names.
      if write_domain_one(host, "sitemap", xml) == :ok do
        drop_other_domain_files(host, ["sitemap"])
      end
    end
  end

  defp write_domain_chunks(host, entries, xsl_style, xsl_enabled) do
    chunks = Enum.chunk_every(entries, @max_urls_per_file)

    written =
      chunks
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {chunk, i} ->
        filename = "sitemap-#{i}"
        xml = build_urlset_xml(chunk, xsl_style, xsl_enabled)

        case write_domain_one(host, filename, xml) do
          :ok -> [filename]
          _ -> []
        end
      end)

    index_xml = build_domain_index_xml(host, written, xsl_style, xsl_enabled)

    if length(written) == length(chunks) and write_domain_one(host, "sitemap", index_xml) == :ok do
      drop_other_domain_files(host, ["sitemap" | written])
    end
  end

  defp write_domain_one(host, filename, xml) do
    case FileStorage.write_domain_sitemap(host, filename, xml) do
      :ok ->
        Cache.put({:domain_xml, host, filename}, xml)
        :ok

      other ->
        other
    end
  end

  # A host that shrank under 50_000 URLs, or flipped to one index, still has
  # `sitemap-3.xml` from the previous run. The file route serves whatever is
  # on disk, so a name this run did not write has to go.
  defp drop_other_domain_files(host, kept) do
    kept = MapSet.new(kept)

    for name <- FileStorage.list_domain_filenames(host),
        domain_chunk?(name),
        not MapSet.member?(kept, name) do
      FileStorage.delete_domain_file(host, name)
    end

    :ok
  end

  defp domain_chunk?("sitemap"), do: true
  defp domain_chunk?(name), do: String.match?(name, ~r/^sitemap-\d+$/)

  defp build_domain_index_xml(host, filenames, xsl_style, xsl_enabled) do
    lastmod = DateTime.utc_now() |> DateTime.to_iso8601()

    # Same prefix handling as the legacy generate_index/4 — hosts served
    # under a non-root url_prefix must reference their chunks there too.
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

  # Hosts with generated dirs that are no longer in the provider list.
  defp cleanup_stale_domain_dirs do
    active_hosts = MapSet.new(DomainMode.domains(), & &1.host)

    for host <- FileStorage.list_domain_hosts(),
        host not in active_hosts do
      FileStorage.delete_domain_files(host)
    end

    :ok
  rescue
    _ -> :ok
  end

  defp do_generate_index(base_url, opts, sources, xsl_style, xsl_enabled) do
    Logger.info("Sitemap: Generating sitemapindex from #{length(sources)} sources")

    # Generate per-module files
    module_infos =
      sources
      |> Enum.flat_map(fn source_module ->
        generate_module(source_module, opts)
      end)

    # Build and save sitemapindex
    index_xml = generate_index(module_infos, base_url, xsl_style, xsl_enabled)
    FileStorage.save_index(index_xml)

    # Clean up stale module files from disabled sources
    cleanup_stale_modules(module_infos)

    generate_domain_sitemaps(nil, base_url, opts, xsl_style, xsl_enabled)

    total_urls = Enum.reduce(module_infos, 0, fn info, acc -> acc + info.url_count end)

    Logger.info(
      "Sitemap: Generated #{length(module_infos)} module files, #{total_urls} total URLs"
    )

    {:ok,
     %{
       index_xml: index_xml,
       modules: module_infos,
       total_urls: total_urls
     }}
  end

  defp do_generate_flat(base_url, opts, sources, xsl_style, xsl_enabled) do
    Logger.info("Sitemap: Generating flat sitemap from #{length(sources)} sources")

    flat_opts = Keyword.put(opts, :force, true)
    entries = collect_all_entries(flat_opts, sources)
    xml = build_urlset_xml(entries, xsl_style, xsl_enabled)
    FileStorage.save_index(xml)

    # Clean up any leftover per-module files
    FileStorage.delete_all_modules()

    generate_domain_sitemaps(entries, base_url, opts, xsl_style, xsl_enabled)

    total_urls = length(entries)

    Logger.info("Sitemap: Generated flat sitemap with #{total_urls} URLs")

    {:ok,
     %{
       index_xml: xml,
       modules: [
         %SitemapFile{filename: "flat", url_count: total_urls, lastmod: UtilsDate.utc_now()}
       ],
       total_urls: total_urls
     }}
  end

  @doc """
  Whether the sitemap is generated (and served) as one flat `<urlset>`.

  `PhoenixKit.Modules.Sitemap.flat_mode?/0` (Router Discovery on), unless an
  enabled source implements `stream/1`: a stream cannot be sorted and merged
  into one file, so its presence switches generation to index mode (see
  "Streaming sources" in `PhoenixKit.Modules.Sitemap.Sources.Source`).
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

  defp safe_enabled?(source) do
    source.enabled?() == true
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  # ── Per-module generation ──────────────────────────────────────────

  @doc """
  Generates sitemap file(s) for a single source module.

  Returns a list of `%SitemapFile{}` structs (one per file generated).
  Empty sources produce no files and return [].
  """
  @spec generate_module(module(), keyword()) :: [SitemapFile.t()]
  def generate_module(source_module, opts \\ []) do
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

      []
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
          |> write_streamed_module_files(source_module, base_filename, xsl_style, xsl_enabled)
        else
          # Single file: collect all entries for this source
          entries = collect_source_entries(source_module, opts)
          build_and_save_module_files(entries, base_filename, xsl_style, xsl_enabled)
        end

      sub_maps when is_list(sub_maps) ->
        # Per-group files; a group whose entries are not a list is streamed.
        # Every group's own file is protected from the others' cleanup: a
        # group `news`'s numbered shape `news-\d+` is also the bare name of a
        # group `news-2`, which a de-duplicated slug often is.
        groups = Enum.map(sub_maps, fn {group_name, _} -> "#{base_filename}-#{group_name}" end)

        sub_maps
        |> Enum.flat_map(fn
          {group_name, entries} when is_list(entries) ->
            filename = "#{base_filename}-#{group_name}"
            build_and_save_module_files(entries, filename, xsl_style, xsl_enabled, groups)

          {group_name, entries} ->
            filename = "#{base_filename}-#{group_name}"

            write_streamed_module_files(
              entries,
              source_module,
              filename,
              xsl_style,
              xsl_enabled,
              groups
            )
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

  # Writes a stream as numbered files of at most @max_urls_per_file entries,
  # one chunk at a time, inside the source's repo transaction (Repo.stream
  # needs one open while it is read). Holds at most two chunks: the one
  # waiting to be written and the next, which decides whether the first is
  # `filename` (only chunk) or `filename-1` (one of several) — the same names
  # `build_and_save_module_files/4` gives a collected source.
  #
  # A failure while reading drops every file of this name for this run, like
  # a `collect/1` that raises.
  defp write_streamed_module_files(
         enumerable,
         source_module,
         filename,
         xsl_style,
         xsl_enabled,
         protected \\ []
       ) do
    reserved = reserved_filenames(protected)

    write = fn ->
      {last, count, infos} =
        enumerable
        |> Stream.chunk_every(@max_urls_per_file)
        |> Enum.reduce({nil, 0, []}, fn chunk, {pending, index, infos} ->
          infos =
            if pending,
              do: [
                write_chunk(
                  pending,
                  chunk_filename(filename, index, reserved),
                  xsl_style,
                  xsl_enabled
                )
                | infos
              ],
              else: infos

          {Enum.uniq_by(chunk, & &1.loc), index + 1, infos}
        end)

      infos =
        case {last, count} do
          {nil, _} ->
            []

          {chunk, 1} ->
            [write_chunk(chunk, filename, xsl_style, xsl_enabled)]

          {chunk, index} ->
            Enum.reverse([
              write_chunk(
                chunk,
                chunk_filename(filename, index, reserved),
                xsl_style,
                xsl_enabled
              )
              | infos
            ])
        end

      delete_other_files(filename, infos, protected)
      infos
    end

    infos = in_stream_transaction(Source.stream_repo(source_module), write)

    Logger.debug(
      "Sitemap: Streamed #{Enum.reduce(infos, 0, &(&1.url_count + &2))} entries " <>
        "from #{inspect(source_module)} into #{length(infos)} file(s)"
    )

    infos
  rescue
    error ->
      drop_streamed_files(source_module, filename, error, protected)
  catch
    :exit, reason ->
      drop_streamed_files(source_module, filename, {:exit, reason}, protected)
  end

  defp in_stream_transaction(nil, fun), do: fun.()

  defp in_stream_transaction(repo, fun) do
    {:ok, result} = repo.transaction(fun, timeout: :infinity)
    result
  end

  # Streamed files are written to disk only, not into the ETS cache: nothing
  # serves module XML from the cache, and caching millions of URLs' worth of
  # XML would put back in memory what streaming kept out of it.
  defp write_chunk(chunk, filename, xsl_style, xsl_enabled) do
    xml = build_urlset_xml(chunk, xsl_style, xsl_enabled)

    case FileStorage.save_module(filename, xml) do
      :ok -> :ok
      {:error, reason} -> raise "could not write #{filename}.xml: #{inspect(reason)}"
    end

    %SitemapFile{
      filename: filename,
      url_count: length(chunk),
      lastmod: latest_lastmod(chunk)
    }
  end

  defp drop_streamed_files(source_module, filename, reason, protected) do
    Logger.warning(
      "Sitemap: Streaming source #{inspect(source_module)} failed while writing " <>
        "#{filename}.xml: #{inspect(reason)} — its files are left out of this run"
    )

    delete_other_files(filename, [], protected)
    []
  end

  # Deletes the files of `filename` (bare or numbered) that this run did not
  # write: a source that shrank from three files to two, or switched between
  # one file and several, left the others on disk — and index mode serves
  # every module file there is.
  #
  # A file that is another known source's own bare file is left alone: a host
  # source may name itself `products-2` (`source_name/0` is any atom and
  # `sitemap_filename/0` any string), and its `sitemap-products-2.xml` has the
  # shape of `sitemap-products`'s second chunk. Without the guard, `products`
  # shrinking to one file deleted the other source's sitemap.
  #
  # `protected` holds the bare files of the same source's other groups, which
  # this name's numbered shape may also match.
  defp delete_other_files(filename, infos, protected) do
    written = MapSet.new(infos, & &1.filename)
    others = MapSet.delete(reserved_filenames(protected), filename)
    numbered = ~r/^#{Regex.escape(filename)}-\d+(?:x\d+)?$/
    legacy = ~r/^(#{Regex.escape(filename)}-\d+)-\d+$/

    for file <- FileStorage.list_module_files(),
        not MapSet.member?(written, file),
        not MapSet.member?(others, file),
        file == filename or Regex.match?(numbered, file) or legacy_chunk?(file, legacy, others) do
      FileStorage.delete_module(file)
    end

    :ok
  end

  # An old collision suffix also looks like a numbered sibling's own chunk.
  defp legacy_chunk?(file, pattern, others) do
    case Regex.run(pattern, file, capture: :all_but_first) do
      [parent] -> not MapSet.member?(others, parent)
      _ -> false
    end
  end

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

  # Build urlset XML, auto-split at 50k, save files, return module_info list
  defp build_and_save_module_files(
         entries,
         filename,
         xsl_style,
         xsl_enabled,
         protected \\ []
       ) do
    infos = save_module_files(entries, filename, xsl_style, xsl_enabled, protected)
    delete_other_files(filename, infos, protected)
    infos
  end

  defp save_module_files(entries, filename, xsl_style, xsl_enabled, protected) do
    if entries == [] do
      []
    else
      reserved = reserved_filenames(protected)

      if length(entries) > @max_urls_per_file do
        # Auto-split into numbered files
        entries
        |> Enum.chunk_every(@max_urls_per_file)
        |> Enum.with_index(1)
        |> Enum.map(fn {chunk, index} ->
          numbered_filename = chunk_filename(filename, index, reserved)
          xml = build_urlset_xml(chunk, xsl_style, xsl_enabled)
          FileStorage.save_module(numbered_filename, xml)
          Cache.put_module(numbered_filename, xml)

          %SitemapFile{
            filename: numbered_filename,
            url_count: length(chunk),
            lastmod: latest_lastmod(chunk)
          }
        end)
      else
        xml = build_urlset_xml(entries, xsl_style, xsl_enabled)
        FileStorage.save_module(filename, xml)
        Cache.put_module(filename, xml)

        [
          %SitemapFile{
            filename: filename,
            url_count: length(entries),
            lastmod: latest_lastmod(entries)
          }
        ]
      end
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
  Generates XML sitemap. Returns the sitemapindex XML.

  Delegates to `generate_all/1` and returns the index XML for backward compatibility.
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
  Generates HTML sitemap from all enabled sources.

  Delegates to `PhoenixKit.Modules.Sitemap.HtmlGenerator`. The page links to a stylesheet
  the sitemap controller serves (`<prefix>/assets/sitemap/html.css`); it carries no inline
  style.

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

        if cache_enabled do
          case Cache.get(cache_key) do
            {:ok, cached} ->
              Logger.debug("Sitemap: Using cached HTML sitemap (#{style})")
              {:ok, cached}

            :error ->
              entries = collect_all_entries(opts)
              HtmlGenerator.generate(html_opts(opts, base_url), entries, cache_key)
          end
        else
          entries = collect_all_entries(opts)
          HtmlGenerator.generate(html_opts(opts, base_url), entries, cache_key, cache: false)
        end
    end
  end

  # A streaming source is never listed URL by URL in the HTML sitemap (that
  # would materialise it); the page links its XML files instead, with the
  # URL counts recorded by the last generation.
  defp html_opts(opts, base_url) do
    Keyword.put(opts, :streamed_files, streamed_files(base_url))
  end

  defp streamed_files(base_url) do
    case Enum.map(streaming_sources(), &Source.get_sitemap_filename/1) do
      [] ->
        []

      bases ->
        normalized_base = String.trim_trailing(base_url, "/")
        prefix = PhoenixKit.Config.get_url_prefix()
        normalized_prefix = if prefix == "/", do: "", else: prefix

        for %{"filename" => filename} = stat <- Sitemap.get_module_stats(),
            is_binary(filename),
            Enum.any?(bases, &(filename == &1 or String.starts_with?(filename, &1 <> "-"))) do
          %{
            filename: filename,
            url_count: stat["url_count"],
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
  Invalidates all cached sitemaps.
  """
  @spec invalidate_cache() :: :ok
  def invalidate_cache do
    Logger.debug("Sitemap: Invalidating cache")
    Cache.invalidate()
  end

  @doc """
  Invalidates cache AND triggers async regeneration.

  With `phoenix_kit_seo` installed, asks the SEO module for a rebuild instead
  (its `sitemap_rebuild/0`).
  """
  @spec invalidate_and_regenerate() :: :ok | {:ok, Oban.Job.t()} | {:error, term()}
  def invalidate_and_regenerate do
    case Sitemap.seo_module() do
      nil -> invalidate_and_regenerate_frozen()
      seo -> seo.sitemap_rebuild()
    end
  end

  defp invalidate_and_regenerate_frozen do
    Logger.info("Sitemap: Invalidating cache and triggering regeneration")
    Cache.invalidate()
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
          Logger.warning("Sitemap: Language collection failed: #{inspect(reason)}")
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
    xml_urls = Enum.map(entries, &UrlEntry.to_xml/1)
    xsl_line = build_xsl_line(xsl_style, xsl_enabled)

    [@xml_declaration, xsl_line, @urlset_open, Enum.join(xml_urls, "\n"), @urlset_close]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp build_xsl_line(xsl_style, true) when xsl_style in @valid_xsl_styles do
    prefix = PhoenixKit.Config.get_url_prefix()
    normalized_prefix = if prefix == "/", do: "", else: prefix
    version = UtilsDate.utc_now() |> DateTime.to_unix()

    # The prefix is configured text, so the href is XML-escaped for the attribute it lands in.
    ~s(<?xml-stylesheet type="text/xsl" href="#{UrlEntry.escape_xml(normalized_prefix)}/assets/sitemap/#{xsl_style}?v=#{version}"?>)
  end

  defp build_xsl_line(_, _), do: ""

  defp build_index_xsl_line(xsl_style, true) when xsl_style in @valid_xsl_styles do
    prefix = PhoenixKit.Config.get_url_prefix()
    normalized_prefix = if prefix == "/", do: "", else: prefix
    version = UtilsDate.utc_now() |> DateTime.to_unix()

    # The prefix is configured text, so the href is XML-escaped for the attribute it lands in.
    ~s(<?xml-stylesheet type="text/xsl" href="#{UrlEntry.escape_xml(normalized_prefix)}/assets/sitemap-index/#{xsl_style}?v=#{version}"?>)
  end

  defp build_index_xsl_line(_, _), do: ""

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

  # Remove module files that are no longer generated by any enabled source
  defp cleanup_stale_modules(current_module_infos) do
    current_filenames = MapSet.new(Enum.map(current_module_infos, & &1.filename))
    existing_files = FileStorage.list_module_files()

    Enum.each(existing_files, fn file ->
      unless MapSet.member?(current_filenames, file) do
        Logger.debug("Sitemap: Cleaning up stale module file: #{file}.xml")
        FileStorage.delete_module(file)
      end
    end)
  end
end
