# Sitemap storage: a durable master copy, served from local disk

Status: built on 2026-12-22 (core migration V243, branch `sitemap-db`), not
yet released. What was dropped or changed while building is at the end, under
"Built". Reviewed by four external
models (codex, zai, kimi, vibe) before it was written down; their findings are
folded in below and the holes they found in today's code are listed in
"Today's holes".

## Why the sitemap is stored in files today

The generated sitemap is written to files and served by reading those files,
so that a flood of `/sitemap.xml` requests (an attack, or a crawler surge)
costs one cached file read each and never a database query or a generation.
The response carries `Cache-Control: public, max-age=3600` and an ETag, and a
repeat visitor gets a 304 before the body is read
(`web/controller.ex`, `serve_file_with_etag/3`). That goal is right and this
plan keeps it.

## What goes wrong

The files live in the library's own package directory:
`FileStorage.storage_dir/0` is `:code.priv_dir(:phoenix_kit)/static`, which is
`deps/phoenix_kit/priv/static` in development and a directory inside the
release in production. That directory belongs to the dependency, not to the
site, so ordinary operations replace it:

- **Liftavo, December 2026.** The deploy rsyncs `deps/` from the dev box to
  production. Dev's empty sitemap overwrote production's, and the live site
  served an empty `<urlset>` with 200 twice during launch. The file was present,
  so nothing rebuilt it, and nothing reported a problem. The site worked around
  it by excluding the paths from its rsync.
- `mix deps.get` after a version bump, a new release build and a new container
  all start with an empty or stale directory.
- A release filesystem may be read-only.
- With several app servers, each has its own copy: one rebuilds, the others
  keep serving the old set until their own job runs (`Cache.invalidate/0`
  deletes files only on the node that handled the admin request).

## Options considered

| Option | Survives deploys | Same copy on every server | Flood-proof | Configuration |
|---|---|---|---|---|
| (a) Keep the package directory | no | no | yes, while the file exists | none |
| (b) Configurable host directory + rebuild at boot | only if the host points it at a persistent disk | no (each server builds its own) | yes | needed to be safe |
| **(c) Database master copy + local disk per server** | **yes** | **yes** | **yes** | **none** |
| (d) Object storage + CDN | yes | yes | yes | needs a bucket and a CDN |

(b) has no safe default: a directory inside the host app is replaced by a
release just like the package's own. (d) is the best shape for a host that
already runs object storage and a CDN, but the kit should not require one. (c)
needs only what every PhoenixKit install already has (Postgres and Oban).

## The design

1. **The database holds the master copy.** A new core table stores each file
   of a generation, gzipped: host, file name, body, URL count, content hash,
   generation number. A second small row holds the *published* generation per
   host. This is a core table (the sitemap is part of core), so it goes into
   core's migration chain and `ModuleOwnedTables`' core list. The body column
   is `STORAGE EXTERNAL`: it is already compressed, so Postgres should not try
   again.
2. **Each server serves from its own disk.** On boot, and when the published
   generation changes, a server copies that generation from the database into
   a local directory (`System.tmp_dir()` or a configured one), one file at a
   time, into a new folder, and then switches to it in one step. A request
   reads only that local folder, with the same `Cache-Control`, a content-hash
   ETag (identical on every server, so 304s work behind a load balancer), and
   304s answered before the body is read. Local disk, not ETS: large sitemaps
   reach hundreds of MB uncompressed, and the disk gives the same speed through
   the page cache.
3. **A request never builds the sitemap and never reads the database.**
   - A known file the server has: served from disk.
   - A name not in the current generation's file list: 404, decided from
     memory.
   - A server that has nothing yet (just started, database briefly down):
     503 with `Retry-After`, while a background job fetches the copy.

   That removes on-request generation, and with it the single-flight lock, the
   cooldown and `recently_generated?`, which exist only because requests can
   generate.
4. **Only a background job builds.** The daily Oban job and the admin's
   "regenerate" button enqueue one unique job (`unique:` across the cluster),
   so ten servers booting at once start one build, not ten. If the database
   holds no generation yet (a fresh install, or the first boot after this
   change), the job is enqueued at boot; old files in the package directory are
   ignored.
5. **A new version goes live all at once.** The job writes every file of
   generation N+1, checks that every file the index names exists, and then
   moves the published pointer to N+1 in one short transaction. Servers read
   the pointer, not `max(generation)`, which could pick up an unfinished build.
   A PubSub message after the commit makes servers switch at once; a poll every
   30 to 60 seconds catches a missed message or an unclustered server. The
   previous generation is kept for a while after the switch, so a crawler
   holding the old index (cached for an hour) still finds its chunks. Older
   generations are deleted after that.
6. **A bad build never replaces a good one.** Each source's outcome is recorded:
   success, intentionally empty, or failed. A build in which a source failed,
   or that comes out with zero URLs when the published one had some, is not
   published: the previous generation stays, the admin page shows a warning,
   and the job retries with backoff. A site set to not be indexed
   (`reason: :no_index`) may publish an empty sitemap, because that is
   intended. This check runs only in the job: on a request it would turn every
   legitimately empty site into a rebuild per request.
7. **Unchanged files are not rewritten.** A file whose content hash matches the
   previous generation's is carried forward instead of written again. Today
   every file embeds a `?v=<timestamp>` stylesheet link, which changes every
   file's bytes on each rebuild, so crawlers refetch everything daily; that
   link uses the stylesheet's own hash instead.

## Today's holes

Found by the reviewers and checked in the code. Each is fixed by the design
above, or separately where noted.

1. `/sitemap.xml?format=html` rebuilds every source on every request: it
   passes `cache: false` (`web/controller.ex`, `serve_html`). Under this design
   the HTML view is built by the job like the XML.
2. The single-flight lock does not hold: `:global.trans({__MODULE__,
   :generate}, fun, [node()], 0)` gives every caller the same lock requester,
   and `:global` lets the same requester take a lock it already holds. codex
   ran two processes into it at once on OTP 28. It is removed with
   on-request generation.
3. A missing index file goes straight to `single_flight/1` without the five
   minute cooldown the per-module files have.
4. On a read-only filesystem the index save fails, its result is ignored, and
   every `/sitemap.xml` request generates again.
5. A source that raises is logged and treated as empty
   (`Source.safe_collect`), and a stream that fails partway drops its files.
   One database timeout can remove millions of URLs from the sitemap until the
   next day. Point 6 keeps the old generation instead.
6. Files are overwritten one by one, chunks before the index, and stale chunks
   are deleted before the new index is saved, so a crash mid-rebuild leaves a
   mix. Point 5 replaces this.
7. About eleven settings reads per `/sitemap.xml` request go through uncached
   reads (`sitemap.ex`). Not yet confirmed: check and cache them, so the
   request path is truly free of queries.

## Large sites

The kit's `stream/1` sources write 50,000-URL files. At 3 million URLs that is
60 files. codex measured with the real serializer (`UrlEntry.to_xml/1`,
including alternate-language links): 17 to 21 MB of XML per file, 0.9 to 2 MB
gzipped, so 50 to 120 MB per generation. One write a day of that size is
ordinary for Postgres, given point 7 (unchanged files carried forward), prompt
deletion of old generations, and vacuum. Servers copy one file at a time to
disk, never the whole set into memory, as the streaming writer already does.
The sitemaps.org limit of 50 MB uncompressed per file is checked alongside the
URL count.

Ratelia serves its products from its own route, computing each 50,000-id block
when it is requested. That keeps working untouched; with this design it could
also move back into the kit. A kit mode for on-demand blocks is not part of
this plan. If it is ever built, it needs a cached block count, strict range
checks, a cache per block and one computation per block at a time, or a flood
of invented block numbers becomes a flood of queries.

Object storage with a CDN (option d) remains an option for a host that wants
it; nothing here prevents adding it as a second storage backend later.

## Upgrade

- The migration creates the two tables. Nothing is copied: the first job after
  the upgrade builds the first generation into the database.
- Until it finishes (seconds on most sites), servers answer `/sitemap.xml`
  with 503 and `Retry-After`. Crawlers retry.
- During a rolling deploy, servers still on old code keep serving their package
  files until they are replaced. That is acceptable.
- `mix phoenix_kit.doctor` stops warning about the package directory and
  instead reports the published generation, its age and its URL count.

## Tests to write

- A request with no local copy answers 503 and enqueues one job; a hundred such
  requests enqueue one job and run no query.
- An unknown file name answers 404 with no query.
- A build that raises in one source keeps the previous generation published.
- A build with zero URLs after a non-empty one is not published; a `noindex`
  site publishes its empty sitemap.
- Two servers (two processes with their own directories) switch to a new
  generation after the pointer moves, and never serve a mix.
- The ETag is the same on both servers for the same generation.
- A 304 is answered without reading the body.

## Built

- Tables (V243): `phoenix_kit_sitemap_generations`, `_blobs` (gzipped body,
  one row per distinct content hash, `STORAGE EXTERNAL`), `_files` (one row per
  file of a generation and host, pointing at a blob), `_published` (one pointer
  per host). Code: `Sitemap.Store`, `Sitemap.Build`, `Sitemap.LocalStore`.
- Hole 7 ("uncached settings reads on the request path") was not real: the
  reads go through the 5-minute settings cache. The request path now reads the
  enabled flag from a snapshot `LocalStore` keeps instead, so a database blip
  after the cache expires cannot turn the sitemap off.
- `FileStorage` remains as a read-only view of the published generation; its
  writers and file paths are gone (nothing in `guides/` or the README used
  them).
- A failed or stuck build (failed, or still `building` after 70 minutes) shows
  a warning on the admin page and in `mix phoenix_kit.doctor`.
- Built-in sources re-raise transient database errors
  (`Source.reraise_transient/2`) instead of returning no URLs, so a database
  timeout fails the build rather than publishing a shorter sitemap.
- An intentionally empty sitemap is published when the admin clicks
  "Regenerate All" (the build is queued with `allow_empty: true`).
