# Sitemap

XML sitemaps (`/sitemap.xml`, per-source files under `/sitemaps/`) and an HTML
sitemap, built from **sources**: modules implementing
`PhoenixKit.Modules.Sitemap.Sources.Source`. Its moduledoc is the reference;
this page is the short version.

## Where the sitemap lives

A build (the `:sitemap` Oban job: daily, on a settings change, or the admin's
"Regenerate All") writes every file as one **generation** in the database
(`Sitemap.Store`: gzipped, one copy per distinct content). When every file is
written and no source failed, it moves the **published pointer** to the new
generation in one transaction, and tells every server over PubSub.

Each server copies the published generation to its own disk
(`Sitemap.LocalStore`, under `System.tmp_dir!()` or
`config :phoenix_kit, sitemap: [local_dir: "/path"]`) and serves only from
there. A request never builds the sitemap and never reads the database:

- a known file: sent from disk (gzipped when the client accepts it), with
  `Cache-Control: public, max-age=3600` and an ETag from its content hash (the
  same on every server), `304` before the file is touched;
- an unknown name: `404`;
- nothing copied yet (the server just started, or nothing is published):
  `503` with `Retry-After`, and the server fetches the copy or queues the
  first build.

So a deploy, `mix deps.get`, a new container or a read-only release never
loses the sitemap, and every server serves the same one.

**A bad build never replaces a good one.** A source that raises (or a
transient database error inside a built-in source), a stream that fails
part-way, or a build with no URL while the published one has some, is not
published: the previous generation stays, the admin page shows a warning, and
the job retries. A site set to noindex publishes its empty sitemap. To publish
an intentionally empty sitemap, click "Regenerate All" on the admin page.

The previous generation stays reachable for an hour after a switch (a crawler
may hold the old index that long); older generations are deleted.

## Adding a source

```elixir
config :phoenix_kit, sitemap: [extra_sources: [MyApp.Sitemap.PageSource]]
```

`extra_sources:` adds to the defaults; `sources:` replaces them. A feature
module contributes sources through its `sitemap_sources/0` callback instead.

A source implements `source_name/0`, `enabled?/0` and **one** of:

- `collect(opts)` — returns the full list of `UrlEntry` structs. The generator
  holds it in memory, de-duplicates it, sorts it and (with several languages)
  groups translations into hreflang alternates.
- `stream(opts)` — returns a lazy `Enumerable` of `UrlEntry` structs, for
  sources with too many URLs to hold in memory (hundreds of thousands, millions).

## Streaming sources

```elixir
defmodule MyApp.Sitemap.ProductSource do
  @behaviour PhoenixKit.Modules.Sitemap.Sources.Source

  import Ecto.Query
  alias PhoenixKit.Modules.Sitemap.UrlEntry

  @impl true
  def source_name, do: :products

  @impl true
  def enabled?, do: true

  @impl true
  def stream(opts) do
    base_url = Keyword.fetch!(opts, :base_url)

    from(p in MyApp.Product, where: p.published, order_by: p.id, select: {p.slug, p.updated_at})
    |> MyApp.Repo.stream(max_rows: 1_000)
    |> Stream.map(fn {slug, updated_at} ->
      UrlEntry.new(%{loc: base_url <> "/products/" <> slug, lastmod: updated_at, source: :products})
    end)
  end
end
```

- **Transaction.** `Repo.stream/2` must be enumerated inside a transaction. The
  generator opens it (`repo.transaction(..., timeout: :infinity)` on
  PhoenixKit's repo) around the whole read, so `stream/1` returns the stream
  as above and must not wrap it in a transaction of its own (the stream would
  escape it). A source on another repo returns that repo from `stream_repo/0`;
  one that needs no database returns `nil`.
- **Files.** Written 50,000 URLs at a time as the stream is read:
  `sitemap-products.xml` when it fits one file, otherwise
  `sitemap-products-1.xml`, `-2.xml`, ... (the same names a collected source
  gets). The index lists them, and URL counts are summed while streaming.
- **Order and duplicates.** Written in stream order (order the query);
  duplicates are dropped only within each 50,000-URL chunk.
- **Languages.** `stream/1` is called once per enabled language
  (`opts[:language]`, `opts[:all_languages]`), and nothing is grouped across
  languages: an entry with translations carries its own `alternates`.
- **Flat mode.** Flat mode (Router Discovery on) writes one sorted `<urlset>`,
  which a stream cannot go into. While an enabled streaming source exists the
  site is generated and served in index mode, with a warning in the log.
- **HTML sitemap and domain mode.** A streamed source is not listed URL by
  URL in the HTML sitemap (it shows a link per XML file with its URL count)
  and is not part of the per-domain sitemaps.
- **Size.** A file also ends at 50 MB of XML (the sitemaps.org limit), so a
  source with long alternate lists may get more numbered files.
- **Errors.** A stream that raises while being read, like a `collect/1` that
  raises, keeps the whole build from being published: the previous sitemap
  stays until a build succeeds. A source that rescues its own errors should
  call `Source.reraise_transient(error, __STACKTRACE__)` first, so a database
  timeout fails the build instead of dropping its URLs.

## IndexNow

Off by default: the IndexNow switch on Settings -> Sitemap -> Configuration. While it
is on, every newly published generation is followed by an Oban job
(`Sitemap.IndexNowWorker`, queue `:sitemap`) that tells the IndexNow engines (Bing,
which feeds ChatGPT search, Yandex, Seznam, Naver, ...) which URLs changed. Publishing
never waits for it and never fails because of it.

- **The key.** Created when the switch is first turned on (`sitemap_indexnow_key`) and
  kept when it is turned off; "New key" replaces it. The key file is served at
  `/indexnow-<key>.txt` (plain text, that exact name, only while the module and the
  switch are on; anything else under `/indexnow-` is a 404). The route is in the
  `:sitemap` root group; a host that leaves `:sitemap` out of
  `phoenix_kit_routes(root: ...)` has no key file at the root, and the job records
  that instead of sending. The name has a static `indexnow-` prefix because a
  `/<key>.txt` route would shadow a host's routed `robots.txt` or `ads.txt`; the
  protocol accepts any root file named in `keyLocation`.
- **What is sent.** The job compares the new generation with the previous published
  one. A file reused by content hash is unchanged and is never read. From the files
  that changed (or appeared, or disappeared) it sends the URLs that are new or carry a
  new `lastmod`, then the URLs that are gone. With no previous generation (the first
  build, or a retry after the clean-up removed it) every URL is sent; switching IndexNow
  on sends the whole published sitemap once. A URL removed from a changed file but still
  listed in an unchanged one is sent as well (harmless: the engine visits it again). At most 10,000 URLs per request (the
  protocol's limit) and 100,000 per host per generation. Static pages (other than the
  homepage, which carries its newest post's date) and router-discovered pages have no
  content date, so they carry no `lastmod`: they are sent when they appear or
  disappear, not again on every day or deploy.
- **Not sent** while the site is noindex (Crawlers), even when its sitemap is exempt,
  or while the website password gate is on (which also makes the sitemap files and
  llms.txt answer 404 to a client the gate stops).
- **Answers.** 200/202 succeed; 403 (key not valid: on a cluster another server may
  still hold "off" in its settings cache for up to five minutes), 429, 5xx and network
  errors are retried with Oban's backoff; any other 4xx (422: URL not of the host) is
  recorded and not retried. The last result is on the admin card. A retry sends the
  whole generation's submission again, chunks the engine already accepted included
  (IndexNow takes duplicates; the recorded count is the last attempt's).
- **Memory.** The comparison reads every URL of every changed file of both generations
  before the 100,000-per-host cut, so a site with millions of URLs in changed files
  holds them all at once in the job.
- **Another engine** or a test stub: `config :phoenix_kit, sitemap: [indexnow_endpoint:
  "https://www.bing.com/indexnow"]` (default `https://api.indexnow.org/indexnow`, shared
  with every engine).
