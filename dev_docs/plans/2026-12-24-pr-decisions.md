# Decisions on the open questions of PR #1118 (2026-12-24)

Four questions the PR left "for you to decide". Each was read in the code, put to the
external panel (kimi K3.1 Pro answered the brief; codex was out of quota until the
morning and reviewed the diff afterwards), and decided on the arguments.

## 1. The JSON body limit under plug 1.21

**Decided: keep plug 1.21's 1 MB default; the kit sets no `length:` for the host.**

- Upstream core already moved to plug 1.21.0 ("Lib upgrades"), so the hex.audit
  advisory is gone and the question was only the limit.
- plug lowered the default on purpose (security). The host owns its endpoint, and the
  installer never writes the host's `Plug.Parsers` line; an installer that quietly
  raised a security limit on every host is worse than the rare large body.
- The API paths are unaffected: `PhoenixKit.API.BodyGuard` reads them itself (2 MB).
- The one kit route that can plausibly pass 1 MB of JSON is the offline drawing save
  (`PUT /api/media/offline/files/:uuid/shapes`, no bound on shape count or points;
  kimi's finding). `guides/offline-media.md` now says so and shows the host line that
  raises it. A per-route reading in `BodyGuard` for that path was considered and left
  out: it adds a JSON-reading path to a security plug for a rare case. Open for Max.
- The test that broke ("a non-API path with a large body is not touched by the guard")
  posted 2 MB to a non-API path and expected the parser's old 8 MB to let it through;
  plug 1.21 raises `Plug.Parsers.RequestTooLargeError` there instead. The test now
  asserts only what holds on any plug version: the guard did not answer. The stale
  "8 MB" comments in `body_guard.ex` and `endpoint_integration.ex` say "the host's
  limit".

## 2. "Clear All Sitemaps"

**Decided: removed. "Regenerate All" also clears the in-memory cache.**

The published sitemap lives in the database and is replaced by a rebuild, never
cleared, so the button only queued the same rebuild as "Regenerate All" (without
`allow_empty`) under a flash saying everything was cleared. Really deleting the stored
generation would leave crawlers with 404s until the rebuild, for nothing. The one thing
it added, clearing the ETS cache that `Generator.generate_html/1` renders into (a normal
build does not touch it), now happens on "Regenerate All". `Generator.invalidate_and_regenerate/0`
stays: Crawlers and `Sitemap` call it.

## 3. Console agent: deferred items before `:high`

**Decided: keep.** Deferred-first, oldest-sent first, is what keeps a key that keeps
missing the cut from starving; its delay of a `:high` item is bounded while the console
stores anything. Priority-first would let a chronic overflow of `:high`/`:normal` items
starve `:low` ones forever. kimi's edge case (a console that defers every value it gets
never moves the ages on) is an outage of the console, not an ordering problem. No change.

## 4. lastmod and IndexNow

**Decided: pages without a content date carry no `lastmod`.** Static pages said "today"
and router-discovered pages the build time of their module, so IndexNow resubmitted the
static pages daily and every routed page after each deploy, and crawlers learn to
ignore such dates. `lastmod` is optional; `UrlEntry.to_xml/1` omits it when nil and
`IndexNow.url_entries/1` reads a missing one as nil. The homepage keeps its newest
post's date. The sitemap index's per-file `<lastmod>` (the build time when no entry has
a date) is left: it is the file's time, and IndexNow never reads the index.
