# Sitemap: IndexNow submissions

Bing (which feeds ChatGPT search) and the other IndexNow engines pick up a changed page
fastest when the site tells them. Liftavo built this by hand (a key file, a submission
after each import). This puts it in the sitemap module, off by default.

## What it does

- **A switch** on Settings -> Sitemap -> Configuration, off by default
  (`sitemap_indexnow_enabled`). Switching it on creates a random key once
  (`sitemap_indexnow_key`, 32 lowercase hex characters; kept when switched off, so a
  later switch-on reuses it) and queues one submission of the published sitemap.
  "New key" replaces it (the old file answers 404 at once) and submits again.
- **The key file** is served at `/indexnow-<key>.txt`, as `text/plain`, only while the
  Sitemap module and the switch are on, and only for that exact name; anything else
  under `/indexnow-` answers 404 like the sitemap files do while the module is off.
- **After a new generation is published**, an Oban job (`Sitemap.IndexNowWorker`, queue
  `:sitemap`) submits the URLs that changed to `https://api.indexnow.org/indexnow`
  (`host`, `key`, `keyLocation`, `urlList`). The publish never waits on it and never
  fails because of it (the enqueue is rescued and logged).
- **The admin card** shows the key file link and the last submission (time, HTTP status
  or error, URL count, whether the list was cut).

## Why `/indexnow-<key>.txt` and not `/<key>.txt`

The protocol lets the key file sit anywhere on the host when the request names it in
`keyLocation`; it only has to be at the root to cover every URL of the host. A route
matching `/<anything>.txt` at the root would shadow a host route declared after
`phoenix_kit_routes()` (a routed `robots.txt`, `ads.txt`, `humans.txt`): the
integration moduledoc says a kit route always shadows a later host route. The route is
`get "/indexnow-:key"` (a static prefix inside the segment, which Plug's matcher has
supported for a long time), declared in the `:sitemap` root group, so it is only ever
`/indexnow-*`.

A host that leaves `:sitemap` out of `root:` has no key file at the root. The job asks
the host router (`Phoenix.Router.route_info/4`, the router `RouteResolver.get_router/0`
finds) whether the root path reaches the kit's controller and, when it does not,
records "key file not routed at the site root" instead of sending a request that would
come back 403.

## What counts as changed

Compare the new generation with the previous published one (the newest generation older
than this one with a `published_at`: a build superseded before its publish has none;
superseded ones stay two hours, the job runs within seconds):

1. The `.xml` files of both generations, all hosts. A file whose `content_hash` equals
   the file of the same host and name in the previous generation is unchanged and never
   read.
2. The changed new files, their previous versions and the files that disappeared are
   parsed into `{loc, lastmod}`. Sent: the new URLs and those with a new `lastmod`,
   then the URLs that are gone (the protocol takes removed URLs, and the engine drops
   them sooner). A URL cannot move into an unchanged file (that file would have
   changed), so the changed files are enough.
3. Nothing changed: no request. No previous generation (first build, or it was
   already cleaned up when a retry runs): every URL of the generation.
4. URLs are de-duplicated (domain mode writes the primary host's URLs into the default
   set and its own), grouped by their own scheme and host (`keyLocation` follows the
   URL's scheme and port), and sent 10,000 per request, at most 100,000 per host per
   generation; the result says the list was cut.

Known: `Sources.Static` gives its pages today's date as `lastmod`, so they are sent
again on the first build of each day (a handful of URLs). Changing that is a sitemap
decision, not an IndexNow one.

Not sent while the site is noindex (Crawlers), even when the sitemap is exempt from it:
switching on with an old pre-noindex generation published must not push it.

## The job

- `unique: [keys: [:generation, :mode], period: :infinity, states: <not yet done>]`,
  `max_attempts: 5`, Oban's default backoff.
- Re-checks module + switch + key at perform time; off = `{:cancel, :disabled}`.
- `Req.post(endpoint, json: body, receive_timeout: 15s, retry: false)` plus
  `config :phoenix_kit, :sitemap_indexnow_req_options, plug: ...` (only `:plug` is taken,
  as `geolocation_req_options` does) for tests. Endpoint override:
  `config :phoenix_kit, sitemap: [indexnow_endpoint: "https://www.bing.com/indexnow"]`.
- 200 / 202: recorded as sent. 403, 429, 5xx, transport errors: recorded,
  `{:error, _}` so Oban retries (403 because another node may still serve the key file
  from a settings cache that has not seen the switch, up to its five-minute TTL; the
  backoff over five attempts outlasts it). Any other 4xx (400 / 422): recorded,
  `{:cancel, _}` (retrying cannot fix them).
- The result goes into `sitemap_indexnow_last_submission` (JSON, no settings history)
  and over the `sitemap:updates` topic so an open admin page redraws.

## Tests

- Key file: 404 while off, 404 for another key, 200 `text/plain` with the key while on,
  404 again once the module is off.
- Job: builds the documented body (host, key, keyLocation, urlList) against a
  `Req.Test` stub; 202 records success; 403 cancels; 429 returns an error.
- Change detection: an unchanged rebuild queues nothing / submits nothing; one changed
  page submits that page only; first build submits all.
- Switch off: publishing queues no job.

## Review of this plan

kimi (codex was out of quota; zai did not answer in time). Taken: catch exits around
the enqueue, a `handle_info/2` for the new PubSub message (the page has no catch-all),
`metadata: %{sitemap: false}` on the route, actor and `source: "settings"` on the
switch, the noindex guard, de-duplication across domain sets, `keyLocation` from the
URL's scheme, sending removed URLs, batching past 10,000, key rotation. Not taken: a
`:persistent_term` snapshot of the key for the key file (the module switch is read from
`LocalStore`'s snapshot like the sitemap files; the key and the IndexNow switch are two
settings-cache reads, as `hide_disabled_routes` does on every request).

## Review of the diff

kimi and zai. Taken: a 408 is retried; each job carries the key it was queued under (a
key rotated while a job runs got its new job swallowed by `unique`; now the old job
cancels and the new one runs); the job reads the switch and key from the database, not
the node's settings cache; a repeated switch-on queues no second full submission;
`last_submission/0` catches exits; the route test uses a real router and a catch-all
one; doctor's `@kit_root_paths` and `root_routes_option_test` list the route. Not
taken: "`Enum.uniq/1` is quadratic" (it is map-based); a URL listed in two files and
removed from the changed one is sent as removed (documented, harmless).
