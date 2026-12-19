# Offline foundation (core groundwork)

Status: groundwork shipped 2026-12-11 (pieces A–D below); the app-shell
service worker (E) is designed only. Nothing in core or any module calls the
new pieces yet. Guide for module authors: `dev_docs/guides/2026-12-11-offline-foundation.md`.

## Why

The "offline mode" push starts from one working island: Etcher annotations
(`PhoenixKit.Offline`, `config :phoenix_kit, offline_annotations: true`).
Etcher brought its own everything: an IndexedDB database (`etcher-offline`),
a service worker (`etcher-offline-sw.js`, served by core at
`PhoenixKit.Offline.worker_url/0`, registered at scope `/`), a three-way
merge, and a `beforeLogout()` wipe. The next modules (Publishing's editor,
Leaf, forms) should not each grow their own copy. Core gives them the shared,
boring parts; each module keeps its own data semantics.

## What modules will need

1. **Connection status.** Is the LiveView socket up, and does the browser
   think it is online? Three states are enough for UI: `online`, `offline`
   (the browser says so), `reconnecting` (browser online, socket down or never
   joined). Must be readable from CSS (a status pill with no JS of its own)
   and from JS (an event).
2. **Not losing typed work on a dropped connection.** A LiveView form typed
   into while the socket is down loses those keystrokes on reload/close. The
   cheapest protection is the browser's own leave-page prompt while edits were
   made with no connection, cleared once the connection has been back long
   enough for LiveView's form recovery to resend them.
3. **A durable outbox.** Changes made with no connection must survive a
   reload, a crash and a closed tab: an IndexedDB queue per module
   (namespace) and key, readable and removable when the server has accepted
   an entry.
4. **Opening a page offline (app shell).** The page's HTML, JS and CSS from a
   cache when the network is gone. Only Etcher does this today.
5. **Conflict handling.** Whatever was queued offline meets a server that
   moved on. This is per module and cannot be generic (see below).
6. **Security.**
   - Never serve one person's cached authenticated HTML to another person on
     the same device.
   - Logout clears what was stored for the person.
   - Stored data is partitioned per user, so two accounts on one browser
     (multi-session, acting as an organization) never read each other's.
   - Storage is capped (count, size, age): IndexedDB quota is per origin and
     shared with the host app and Etcher.
7. **Service-worker scope.** One registration per scope per origin.
   Registering a second worker script at scope `/` replaces Etcher's (the
   registration is updated to the new script URL), which silently breaks
   offline annotating. Any generic worker has to live with that.

## Options considered

**Connection status**
- (a) Poll `window.liveSocket.isConnected()`: needs the host to expose
  `liveSocket`, polling is not cheap. Rejected.
- (b) Socket callbacks (`liveSocket.socket.onOpen/onClose`): precise but again
  needs `window.liveSocket`. Rejected as the only source.
- (c) Watch the classes LiveView itself puts on the main view's element
  (`phx-connected`, `phx-loading`, `phx-error`, `phx-client-error`,
  `phx-server-error`; LiveView 1.2 `setContainerClasses`) with a
  `MutationObserver` limited to that one element's `class` attribute, plus
  `online`/`offline` window events. Works with any host. **Chosen.**
- Always on vs opt-in: opt-in. It starts when the page has a
  `[data-pk-connection-watch]` or `[data-pk-unsent-guard]` element (checked at
  load and after each LiveView page load), or a script calls
  `PhoenixKitOffline.connection.watch()`. Pages that never opt in get no
  attribute, no observer and no listeners beyond the one-time checks.

**Unsent-work guard**
- (a) Reuse `UploadGuard`'s pattern (a hook adding `beforeunload`): a hook
  needs a LiveView mount, and a socket that is down is exactly the case. 
- (b) Delegated `input`/`beforeinput` capture listeners on the document plus
  a `data-pk-unsent-guard` attribute. Works on controller pages too,
  matching the "declarative handlers" rule in `AGENTS.md`. **Chosen.** The
  `beforeunload` listener is added only while something is dirty (a
  permanent one makes pages ineligible for the back/forward cache in some
  browsers). An edit made in the 30 s before the connection is seen lost
  counts as unsent too (added after the review: a dead socket shows only at
  LiveView's next heartbeat). `data-pk-unsent-settle-ms="manual"` leaves the
  clearing to the module (`pk:unsent-clear` on the server's ack), for a form
  without LiveView form recovery or a slow link.

**Durable store**
- (a) `localStorage`: synchronous, ~5 MB, strings only, no transactions.
  Rejected (`FormDraft` already covers small drafts with it).
- (b) Cache Storage: for responses, not records. Rejected.
- (c) IndexedDB, one database `pk-offline`, one object store `entries`,
  keyed by `[user, namespace, key]`. **Chosen.** A thin backend interface
  (`get/put/delete/list/clear/drop`) with an IndexedDB implementation, so
  tests inject a memory backend; no IndexedDB → a no-op store whose
  `available` is false (never a silent in-memory fallback that only looks
  durable).
- Per-user partition: the user's uuid comes from a marker element that
  `PhoenixKitWeb.Components.Core.OfflineMarker.offline_marker/1` renders
  (`<div hidden data-pk-offline data-pk-offline-user="…">`), **only** when
  `PhoenixKit.Offline.available?/0`. Core renders no user id in any page
  today; the layouts were deliberately not changed: a module that uses the
  store renders the marker on its own page. No marker → the store is not
  available (an opt-in `anonymous: true` uses the partition `anon` for
  signed-out pages). The marker also carries the caps from config.
- Caps (configurable): entries per namespace (default 500), bytes per entry
  as JSON (default 1 MB), age (default 30 days, pruned on open and list).
  `put` rejects over-cap writes with a reason instead of evicting silently:
  an outbox must never drop unsent work behind the module's back.

**Logout cleanup**
- (a) `Clear-Site-Data: "storage"` on the logout response: wipes the host's
  own storage, Etcher's and every service worker. Too broad for a library.
- (b) Intercept clicks on logout links: misses `GET /users/log-out` from a
  bookmark, another tab, a host's own form, and the navigation kills the
  async delete.
- (c) Cookie handshake. The store sets `pk_offline_used=<owner tag>.<random mark>` (path `/`,
  `SameSite=Lax`, not HttpOnly; nothing secret) the first time it writes.
  `UserAuth.log_out_user/1` sees it and answers with `pk_offline_wipe=1`
  (30 days) and an expired `pk_offline_used`. `phoenix_kit.js` checks for
  `pk_offline_wipe` on every page load (one `document.cookie` read), deletes
  the `pk-offline` database and removes the cookie; the store refuses to open
  while the cookie is present. Runs only if the store was ever used, works
  whatever page the logout lands on, survives a logout from another tab of
  the same browser. **Chosen.** The wipe cookie is removed only after the
  delete succeeded (a delete blocked by another tab finishes when that tab
  lets go: every connection closes on `versionchange`; failing, it is tried
  again on the next page). A page remembers the mark it saw; when the mark is
  gone or changed (a logout, then someone's first write), its store refuses
  every operation (`signed_out`) until a reload reads the new marker.
- Not covered: a session ended elsewhere (revoked from another device,
  expired). The data stays on the device, still partitioned by user; the
  next logout on this device wipes it.
- Unsent work at logout: the wipe deletes it. A module that queues offline
  work should warn before logout (future: a core `pending()` count the
  logout links can ask, the way Etcher's `beforeLogout()` does). Left out
  tonight.

**App shell (designed, not shipped)**
- (a) A second worker at `/`: breaks Etcher (one registration per scope).
  Rejected.
- (b) A worker at a narrower scope (`/offline/`): a worker only controls
  pages under its scope, so the pages would have to move. Rejected.
- (c) Reuse Etcher's worker's `keep` protocol for other pages: it is already
  "keep exactly these URLs, network first", but it is Etcher's protocol, and
  its cache is not partitioned per user.
- (d) **Chosen for later:** one core-owned worker that replaces Etcher's at
  the same scope and `importScripts` Etcher's worker code (so the `keep`
  protocol and its cache keep working), adding: per-user cache names
  (`pk-shell:<user>`), the current user told to the worker by each online
  page (a worker cannot read the HttpOnly session cookie), offline
  navigations answered only from the current user's cache, and only for
  pages that opted in. After the review: the current user must come from
  the network, not from page messages (a stale tab of A, or A's cached page
  running offline, would tell the worker "A" after B signed in): the server
  stamps opted-in HTML responses with the person (`x-pk-user`), the worker
  takes the person from the last navigation answered by the network, forgets
  it on any response without one (the signed-out landing page), and answers
  an offline navigation from the cache only when it holds a page of that
  person. Etcher's own cache inside the same worker stays unpartitioned, so
  the logout wipe must clear it too (see Risks). The migration (Etcher's registration → core's
  worker URL) and the logout wipe of every `pk-shell:*` cache need their own
  review, with Etcher's tests and a real browser. Too risky to ship blind
  overnight.

## Chosen layering

| Layer | Where | Switch | Status |
|---|---|---|---|
| A. Connection status | `phoenix_kit.js` → `PhoenixKitOffline.connection`, `<html data-pk-connection>`, `pk:connection` | opt-in per page (attribute or `watch()`), no server switch (stores nothing) | shipped |
| B. Unsent-work guard | `phoenix_kit.js`, `data-pk-unsent-guard` | per element | shipped |
| C. Durable outbox | `phoenix_kit.js` → `PhoenixKitOffline.store(ns)`; marker component | `config :phoenix_kit, :offline, enabled: true` + marker on the page | shipped, unused |
| D. Server switch, helpers, logout wipe | `PhoenixKit.Offline.available?/0`, `config/0`, `OfflineMarker`, `UserAuth.log_out_user/1` | same | shipped |
| E. App shell worker | `priv/static/assets/phoenix_kit_offline_sw.js` + Etcher's, served at `Offline.worker_url/0`; `x-pk-user`; `PhoenixKitOffline.worker` | either switch (`worker_on?/0`) | built 2026-12-17 (option d; the person from network responses only) |

`PhoenixKit.Offline.enabled?/0` keeps meaning "Etcher's offline annotating"
(`offline_annotations: true`), and the Etcher worker's URL, headers and
registration are untouched. The two switches are independent.

## Conflict and merge: who owns what

Core moves bytes; modules own meaning.
- **Core:** storage, partition, caps, wipe, connection signal.
- **Module:** what an entry is (a whole draft, an operation), its `base`
  (the server version it was made against: `lock_version`, `updated_at`, a
  content hash), sending it (its own `pushEvent` on `pk:connection` →
  `online`), the server's check of `base`, and the resolution: last writer
  wins per field, a three-way merge (Etcher's shapes), or asking the person.
- Entries should carry a client-generated id so a replay is idempotent on
  the server (two tabs draining one outbox, a reply lost on the way).
- Two tabs: a later core `drain(ns, send)` would take a Web Lock
  (`navigator.locks.request("pk-offline:" + ns)`) so one tab drains at a
  time. Left out tonight: nothing drains yet.
- Leaf (`alexdont/leaf#40`): if Leaf accepts an outbox adapter
  (`put/list/remove`), core's store is that adapter.

## Deliberately left out

- The app-shell worker (E) and any change to Etcher's worker or registration.
- Calling Etcher's `beforeLogout()`/`forget()` on logout (see Risks).
- Wiring into Publishing or any module; no layout renders the marker.
- A `drain` helper, retries, backoff, Web Locks.
- Encryption at rest: IndexedDB is readable by anyone with the device
  profile; a per-user key held in memory would not survive a reload offline.
- Any visible UI. Modules style `html[data-pk-connection=…]` themselves.

## Risks and known gaps

- **Fixed 2026-12-17:** logging out now forgets Etcher's copies too, after
  asking about unsent changes (the offline sources in the guide, "What the
  device keeps, at logout"). The paragraph below is the original finding.
- **Etcher keeps data after logout (pre-existing).** Core never calls
  `Etcher.offline.beforeLogout()`, so the `etcher-offline` database, its
  cached pages and its worker survive a logout. Offline, the worker can
  answer a kept page of the previous person. Fix candidate: let the
  `pk_offline_wipe` handshake also call `Etcher.offline.forget()` when
  annotations are on. Not done tonight (the brief: no Etcher behaviour change).
- The connection state reads LiveView's class names; a LiveView release that
  renames them would leave the state stuck at the browser's `online` value.
  Pinned by a test against the names in `deps/phoenix_live_view`.
- The unsent guard only knows about edits made while not online; edits made
  online but not yet acknowledged by the server are not covered (LiveView
  has no per-event ack signal for `phx-change`).

## Second opinion (codex, zai)

Both seats got this note (before the fold-ins above) with six numbered
questions and were asked for failing scenarios. What held up, and what was
done:

- **Silent socket death (zai 2, codex 1):** LiveView keeps `phx-connected`
  until the next heartbeat fails, so edits typed in that window looked
  "online". Folded in: the 30 s lookback. Remaining: a controller page with
  no LiveView only has `navigator.onLine`, which says nothing about a
  captive portal; documented in the guide.
- **Settle timer vs form recovery (both, 2):** 3 s can clear before a slow
  recovery lands, and a form without recovery sends nothing. Folded in:
  `"manual"` and the guide's advice to clear on the server's ack. The
  prompt-for-nothing case (recovered, then leaving inside 3 s) is accepted.
- **Multi-tab wipe (both, 3):** a blocked delete, or a stale tab writing
  after the wipe. Already in the build: `versionchange` closes, cookie kept
  until success. Folded in: the used mark is a random value, so a stale tab
  is refused even after another person's first write sets a new one.
  Final review (codex): a tab that never saw a mark adopted any mark it
  found, so a stale tab of A could still write under A after B's first
  write. The mark now starts with a short tag of its writer (FNV-1a of the
  uuid, not secret); such a tab refuses a mark tagged for another person
  (`signed_out`). Also from that round: the size cap counts UTF-8 bytes,
  a wipe in progress refuses the store, and a page with no IndexedDB keeps
  the wipe cookie instead of dropping it with nothing deleted. Accepted, not
  changed: the caps are checked outside one transaction (two tabs can each
  write the last free entry), an edit before the first LiveView join is not
  guarded, the `anon` partition is shared by every signed-out visitor of the
  device (opt-in; signed-out data only), and a logout racing another tab's
  first write sends no wipe.
- **Cookie path (both, 3):** checked: `Path=/` is explicit on both cookies,
  the wipe cookie is not HttpOnly, `Secure` follows the request scheme.
- **Stale identity (both, 4):** a tab keeps the marker it rendered with.
  Mitigated by the `signed_out` refusal above; the rest is the module's
  replay rule, now a helper: `OfflineMarker.owner_matches?/2` (an entry is
  applied only for the person who wrote it). Logout of one account wipes
  the whole device store, the other account's entries included: accepted,
  documented (logout means "this device forgets").
- **App shell identity (both, 5):** "current user told by pages" is
  last-writer-wins; replaced in the design by identity from network
  responses (above).
- **Etcher cleanup at logout (both, 6):** both say it must not be left out:
  Etcher's cached pages and database survive logout today, and offline the
  worker can answer the previous person's kept page. Not shipped: the brief
  forbids any change to the Etcher path tonight, and wiping deletes
  unsynced annotations without Etcher's own question. **Recommended next
  step for Max:** on the `pk_offline_wipe` page load also run Etcher's
  `forget()` (or core's copy of it) when `offline_annotations` is on, after
  a `pending()` check that asks in the kit's dialog.
- Not taken: zai's "assert a `phx-disconnected` class": LiveView 1.2 has
  none; the test pins the five names it does set.
