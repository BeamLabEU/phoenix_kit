# Offline foundation: what a module can use

Core groundwork for working with no connection. All of it is opt-in (the
switch below). Core's own user is Media: a folder downloaded for use with
no connection ("Media folders available offline" and the sections after
it), and Etcher's offline annotating in the media viewer. Design, options
and the review: `dev_docs/plans/2026-12-11-offline-foundation.md`.

## The switch: Settings → General → Features → Offline mode

Off by default. An admin turns it on and chooses who gets it: everyone, or
only people acting in chosen roles. It covers the browser outbox below and
Etcher's offline annotating in the media viewer together.

| Setting | Values | Read with |
|---|---|---|
| `offline_mode_enabled` | `"true"` / `"false"` | `Offline.mode_enabled?/0`; per part `enabled?/0` (Etcher), `available?/0` (outbox) |
| `offline_mode_roles` | `":all"` (default), `":none"`, or role names one per line | `Offline.allowed_roles/0`, `allowed?/1` |

A module asks per person: `PhoenixKit.Offline.available_for?(scope)` (the
switch and the person's roles). Roles are matched by name against
`Scope.user_roles/1`, so someone using the role switcher counts only the
role they act as. "Nobody" is stored as `":none"`, never as an empty value:
the settings form writes the default (everyone) over an empty one. A
signed-out visitor is included only when it is for everyone.

Before anyone saves the setting, each part follows its old config key, so a
host that set `config :phoenix_kit, :offline, enabled: true` or
`offline_annotations: true` keeps it after upgrading. Once the setting is
saved, the config `enabled:` key no longer matters; the outbox caps stay in
config.

Not a permission key on purpose: holding any permission opens the admin
area (`Scope.can_access_admin_area?/1`), so an "offline" permission given
to the User role would let every user into `/admin`.

| Piece | Needs | Stores anything |
|---|---|---|
| Connection status | an attribute on the page | no |
| Unsent-work guard | `data-pk-unsent-guard` on an element | no |
| Browser outbox | offline mode on for the person + the marker on the page | yes (IndexedDB) |

All three live in `phoenix_kit.js` (`window.PhoenixKitOffline`), so they work
on any page that loads it, LiveView or controller.

## Connection status

Any element with `data-pk-connection-watch` (or `data-pk-unsent-guard`) on
the page, or a script calling `PhoenixKitOffline.connection.watch()`, starts
it. From then on `<html>` carries

    data-pk-connection="online" | "offline" | "reconnecting"

and `window` gets a `pk:connection` event (`detail: {state, previous}`) on
every change. `offline` is the browser saying so (`navigator.onLine`);
`reconnecting` is the LiveView socket down, or a view that has not joined
within 10 s. Read from the classes LiveView puts on the main view; no
`window.liveSocket` needed. A page without LiveView follows the browser alone.

Show status with CSS only:

```heex
<span data-pk-connection-watch class="pk-conn-badge hidden badge badge-warning">
  {gettext("Offline: changes are kept on this device")}
</span>
```

```css
html[data-pk-connection="offline"] .pk-conn-badge,
html[data-pk-connection="reconnecting"] .pk-conn-badge { display: inline-flex; }
```

From JS: `window.addEventListener("pk:connection", e => e.detail.state === "online" && drain())`.

Limits: a socket that died silently reads `online` until LiveView's next
heartbeat (up to ~30 s); a controller page cannot tell a captive portal from
the internet.

## Unsent-work guard

```heex
<div data-pk-unsent-guard data-pk-unsent-settle-ms="3000">
  <.form for={@form} id="post-form" phx-change="validate">…</.form>
</div>
```

An edit inside (`input` / `beforeinput`) while the connection is not `online`,
or in the 30 s before it was seen lost, marks the element `data-pk-unsent`
(it dispatches `pk:unsent` with `detail.dirty`), and leaving the page asks
the browser's leave-page question. The mark clears `data-pk-unsent-settle-ms`
(default 3000) after the connection is back, time for LiveView's form
recovery to resend the form, or at once on a `pk:unsent-clear` event
dispatched on or inside the element. `"manual"` waits for that event only:
use it when the form has no LiveView recovery, or clear on the server's
acknowledgement:

```elixir
# after the module saved what came back
push_event(socket, "post-saved", %{})
```
```js
this.handleEvent("post-saved", () => this.el.dispatchEvent(new CustomEvent("pk:unsent-clear", {bubbles: true})))
```

No attribute, no effect; the `beforeunload` listener exists only while
something is marked. `PhoenixKitOffline.unsent.dirty()` lists the marked
elements.

## Browser outbox

1. An admin turns offline mode on (above). The caps are the host's config:

   ```elixir
   config :phoenix_kit, :offline,
     max_entries: 500,           # per namespace, per person
     max_entry_bytes: 1_000_000, # one entry as JSON text, UTF-8 bytes
     max_age_days: 30            # older entries are dropped when read
   ```

   `PhoenixKit.Offline.available_for?(scope)` says whether it is on for a
   person.

2. The module's page renders the marker (nothing renders while offline mode
   is off for the person; core's layouts do not render it):

   ```heex
   <PhoenixKitWeb.Components.Core.OfflineMarker.offline_marker scope={@phoenix_kit_current_scope} />
   ```

   `anonymous` also gives a signed-out visitor the shared partition `anon`
   (only while offline mode is for everyone); the store must then be opened
   with `{anonymous: true}` too.

3. The module's hook uses it:

   ```js
   const box = window.PhoenixKitOffline.store("publishing");   // namespace
   if (box.available) {
     await box.put(postUuid, {base: lockVersion, body, op_id: crypto.randomUUID()});
     const pending = await box.list();   // [{key, value, at, user, namespace}], oldest first
     await box.remove(postUuid);         // once the server accepted it
   }
   ```

   `get(key)`, `clear()` too. Every method returns a promise. Values go
   through JSON. A refused write rejects with `err.reason`: `unavailable`
   (no IndexedDB, no marker, a bad namespace), `too_large`, `full` (the
   namespace holds `max_entries`; replacing a kept key is always allowed),
   `invalid` (not JSON), `wiped` (a logout's wipe is pending), `signed_out`
   (a logout happened since this page loaded). Nothing is evicted silently.

4. Sending entries back is the module's job, and so is the conflict rule.
   Send the entry's `user` along and check it on the server:

   ```elixir
   if OfflineMarker.owner_matches?(socket.assigns.phoenix_kit_current_scope, user) do
     # compare entry["base"] with the record, then apply, merge or ask
   end
   ```

   A tab keeps the marker it was rendered with, so an entry can arrive from a
   page of a person who has since signed out. Give entries an id
   (`op_id`) so a replay is idempotent: two tabs may send the same entry.

**Logout.** The first write sets the cookie `pk_offline_used`. Every logout
(`UserAuth.log_out_user/1`, and logging out one account of several) answers
it with `pk_offline_wipe` (`PhoenixKit.Offline.after_logout/1`); the next page
that loads `phoenix_kit.js` deletes the whole outbox database, every person
and namespace, and only then drops the cookie. A logout therefore loses
unsent entries; the logout question (next section) asks about them first.
The mark carries a short tag of its writer, so a tab that
was open before anything was written refuses (`signed_out`) once another
person wrote. If local storage is available, a completed wipe also changes
`localStorage["pk_offline_wipe"]`. This value contains no account details.
It tells an idle tab that missed both cookie changes to refuse further writes
until reloaded. If a session is revoked or expires elsewhere, the data stays
partitioned until the next logout on the device.

## Turning it off, or taking someone out of the roles

Nothing is deleted from devices at that moment. What a device keeps (the
outbox, kept pages, downloaded folders, Etcher's copies) stays until that
browser's next logout, which forgets it whatever the switch says (see the
next section). The offline service worker stays registered: core then
answers its update check with a 404 (`AssetsController`), and a browser
keeps the old worker when the update fails, so until the next logout a
device that went offline still opens its kept pages with no connection.
A logout does not unregister the worker (see the plan's Risks); a
kill-switch worker (one that unregisters itself) would; it is not built.

## What the device keeps, at logout

Everything a device keeps for offline use is the signed-in person's, so a
logout takes it all. `phoenix_kit.js` knows each kind of thing kept as a
**source**:

```js
window.PhoenixKitOffline.source("my_module", {
  kept:    () => Promise<boolean>,        // anything on this device at all? (cheap)
  pending: () => Promise<number | null>,  // changes not sent yet; null = cannot tell
  forget:  () => Promise                  // delete it all
});
```

Built in: `outbox` (the store above; every entry counts as unsent),
`caches` (every browser cache named `pk-…`, the prefix for core's own
offline copies) and `etcher` (Etcher's offline pages, pictures, shapes and
photos waiting for upload; its count loads Etcher only when Etcher's
database exists, its forget does not need Etcher). Register a source when
your script runs; registering a name again replaces it. A module that keeps
its data in the outbox or in a `pk-…` cache needs no source of its own.

A click on any link to `/users/log-out` (core's menus, the confirmation and
referral pages, a host's own) is held while the sources are asked:

- nothing kept anywhere: the logout goes straight on;
- kept, nothing unsent: everything is forgotten, then the logout;
- unsent changes: the kit's dialog asks "Log out and delete unsent changes?"
  with the count (or "may not be sent yet" when a source could not tell).
  Cancel stays signed in and keeps everything; confirming forgets
  everything, then logs out.

A source that does not answer within 4 s is skipped, so a logout is never
stuck. The page after a logout (`pk_offline_wipe`, sent at every logout
while offline annotating is on, or once the outbox was used) forgets every
source again, for a logout that came another way. `PhoenixKitOffline.pending()`,
`forgetAll()` and `beforeLogout()` are there for a module's own sign-out
button. `window.PhoenixKitConfirm.ask({text, title, confirm, cancel,
danger})` is the kit's confirm dialog from code (resolves true or false).

## The offline service worker

A site has one service worker per scope. Core serves it at
`PhoenixKit.Offline.worker_url/0` while either switch is on
(`worker_on?/0`): core's part (`priv/static/assets/phoenix_kit_offline_sw.js`)
and then Etcher's worker, in one file (`worker_script/0`). Etcher's layer
registers that URL already, so browsers that had Etcher's worker get this
one in place. Do not register another worker at `/`.

- **Whose copies.** Every kit page's HTML response carries `x-pk-user`
  (the person's uuid, or `anon`; `Offline.stamp_identity/1` in the kit's
  pipeline). The worker takes the person from the network's answer to the
  request that started last (not the answer that came last: a slow page
  asked for in another tab before someone else signed in must not bring
  the earlier person back), keeps it in `pk-sw-state` with that start
  time, and answers from kept copies only for them, and from none after
  an `anon` page. A page's own message never names the person. Switching
  accounts in one browser is not a logout, so this is what keeps one
  account's copies from another.
- **Etcher's copies.** Etcher's cache is one for the whole browser. Its
  copy of a page is answered only when that copy's own `x-pk-user` (the
  header of the answer Etcher stored) names the person signed in; a page
  copy that names nobody (kept before 3.13.0, or a host page without the
  header: plug `PhoenixKit.Offline.stamp_identity/1` into its pipeline) is
  not answered. A file copy (a script, a tile) names nobody and is
  answered while someone is signed in. This holds for the host's own
  pages too: the worker's scope is `/`, and core's part answers every
  navigation of the site's origin (outside the kit's prefix as well:
  online that is the network, unchanged), so Etcher's listener never hands
  out a page copy without the check. When Etcher is asked to keep a page
  (`etcher-offline:keep`) before the worker has seen any page (it was just
  registered), core's part reads that page too, so the first reload with
  no connection already knows whose copy it is.
- **Waiting.** A navigation gets six seconds before a kept copy answers
  it. With no kept copy the worker waits for the network as long as it
  takes: a slow page is not an offline one. Other requests that nothing on
  the device holds go to the network with no time limit.
- **Keeping a page.** On a page with the `OfflineMarker`
  (`data-pk-offline-sw` names the worker),
  `PhoenixKitOffline.worker.keepPage(extraUrls)` registers the worker and has
  it keep the page and the scripts and styles it needs in a per-account
  cache. It uses both the page's tags and files loaded without a tag (a
  module's imports, read from Resource Timing). Required, and counted in
  the reply: the page, its files of the site's origin, `extraUrls`, the
  script the kit ran from (`PhoenixKitInternals.kitScript`: from
  `currentScript`, or for a module, which has none, from the stack of an
  error made while it evaluates; `phoenix_kit.js`, or the host bundle that
  imports it), the kit's own files by name (`phoenix_kit.js`,
  `phoenix_kit_modules.js`, `phoenix_kit_admin.js`, digested or not), the
  tags the host marks `data-pk-offline-required`, and the page's files of
  the origin of `extraUrls` or the kit's script, wherever these live (the
  kit's assets on a CDN, `PHOENIX_KIT_LIB_BASE`). Another origin's file (a
  host's analytics) is kept when it comes and not counted. A file of
  another origin is asked for with CORS, so the answer says whether it
  came; from an asset origin that sends no CORS headers the worker gets an
  opaque answer that may be an error page and reports it as `unverified`:
  Media then says the folder is not ready and why.
- **Deployments.** A host can set a public `:build_id` string under
  `config :phoenix_kit, :offline`. `Offline.build_id/0` encodes it for
  both `data-pk-offline-build` (the layout globals and the offline marker)
  and the HTML response header `x-pk-build` (in `stamp_identity/1`).
  The tab captures the original document's value at startup, before a
  LiveView patch can change it. After checking who owns the fresh page,
  the worker compares the header with the tab's value. A mismatch in
  either direction returns `reason: "reload"` before parsing or fetching
  assets. Matching and unconfigured builds still get the following checks.
  - The worker posts `{type: "pk-offline:check", check, html, url}` to
    `event.source` and waits ten seconds for `{type: "pk-offline:checked",
    check, files, marked, inline}` from that client. A missing reply or
    list refuses the save. The worker keeps exactly the response it sent.
  - The tab parses the HTML into inert template content. Setting
    `template.innerHTML` parses with scripting disabled in Chromium. A
    paragraph or comment in an HTML `noscript` can then hide later scripts.
    When the input contains `<noscript`, `parsePage` instead starts the
    parser in a detached element of the live document with the input
    inside template wrappers. This keeps scripting-enabled parsing rules
    without loading images, upgrading custom elements or running scripts.
    Each possible template end tag gets a spare wrapper so even stray
    closing tags cannot expose the input to the live document. The check
    refuses to proceed if the input escapes its innermost wrapper or
    would require more than 128 wrappers, to stay below browser depth
    limits.
  - `pageFiles` walks scripts, stylesheet links and bases in document
    order for both pages. The first HTML base applies to subsequent
    references. The stylesheet relation is a case-insensitive token.
    Only HTML `noscript` suppresses files. SVG scripts use `href` then
    `xlink:href`. Resource Timing supplements only the live tab's list.
  - `freshMatches` checks each file on the site's origin, on a kit origin,
    named by `KIT_FILE`, or marked required against the tab's required
    list. `factsMatch` compares library names in inline `PHOENIX_KIT_LIBS`
    and fetched `phoenix_kit_modules.js`. Hosts should still version asset
    URLs when contents or imports change.
  - `mix test.browser` runs `test/browser/offline.cjs` as part of
    `mix prerelease`. Setup is in [CONTRIBUTING.md](../../CONTRIBUTING.md#browser-checks-for-releases).
    [The review](../reviews/2026-12-20-offline-scanner-replacement/CODEX_REVIEW.md)
    records the comparison with 3.13.0.
- **Replacing a saved page.** The worker alternates between
  `pk-shell:<person>` and `pk-shell:<person>:1`. It copies other paths
  and assets into the inactive cache and writes the new page and every
  required file there. It switches the account's pointer in `pk-sw-state`
  only after those writes finish. On upgrade the original cache still
  works without a pointer. Saves from different tabs take turns writing.
  An interrupted response, a rejected cache entry or a failed switch
  leaves the previous copy active. Allow room for two copies of the page
  and its assets. Photo packs are stored separately.
- **Optional files.** The worker replies as soon as the required files
  are ready. It then refreshes optional files in the background with
  a six-second fetch limit. A checked response can replace a previous
  optional copy. An opaque response can only fill an empty entry.
  The worker marks the cached request with `x-pk-optional` locally.
  It never sends this header to the server. If another saved page
  requires the same URL, only a required download can replace it.
  Older caches lack the marker, so the worker protects their checked
  entries as required and still refreshes opaque entries.
- **Opening offline.** The worker serves saved files on a cold start too
  (only scripts and styles for other origins). It adds
  `<meta name="pk-offline-copy">` to the saved HTML. A LiveView page
  needs JavaScript of its own to work from local data.
- **Downloads (packs).** A cache named `pk-pack:<person>:<pack>` holding a
  file under `<origin>/__pk_file__/<uuid>/<variant>` (header `x-pk-v`: the
  file's version, the `v` of its URL) answers that file's URL whatever its
  token, at once while the version matches. Another version goes to the
  network first; the older copy answers only to show something when the
  network fails, never a download (the downloader adds `pk_download=1` to
  the URL), or it would be stored as the new version. The file route
  answers such a download `409` for a version that is no longer current,
  instead of redirecting to the current one, and for a stand-in (the
  placeholder while an edit renders or after it failed, a size not made
  yet or another size in its place), which an ordinary request still gets.
  The downloader also refuses an answer redirected to another `v`, or
  carrying `x-variant-status` (a stand-in): the pack stays incomplete
  and the next download reads a new manifest. (A marker in the URL, not a
  header: a redirect to a bucket of another origin would need a preflight
  for a header.)
  Write the cache from the page, then call
  `PhoenixKitOffline.worker.packsChanged()`.
- Requests the worker does not hold go on to Etcher's part unchanged. Offline,
  a navigation gets the page kept under that path (one per path, whatever
  the query: the page shows what the query names itself), and only for a
  path nothing kept, Etcher's copy of exactly that URL (a board). Etcher's
  copy may be older than the last download, so it never wins over it.

All of it is named `pk-…`, so the logout takes it.

### Offline packs (`PhoenixKitOffline.packs`)

The page-side downloader for packs, for any page with the `OfflineMarker`:

- `download(manifest, {onProgress, concurrency, pauseMs})`: a manifest is
  `{id, label, href, kind, files: [{uuid, variant, url, v, bytes}], <section>: [...]}`.
  It fetches only what the pack lacks or holds in another version (`x-pk-v`),
  three at a time with a short pause, a server error tried again and a
  refusal not, removes what the manifest no longer lists, then hands each
  other section to the code registered for it and tells the worker. Before
  anything starts it checks the device's free space
  (`navigator.storage.estimate`: room for it plus 10% and 20 MB, or
  `reason: "no_space"`) and asks for persistent storage. Interrupted, the
  next run fetches only what is still missing. A file is stored only in
  the version the manifest names: an answer that says it is another
  (`x-pk-v`) counts as failed. A pack is `complete` only after a run that
  got every file and, with `opts.confirm` (a function resolving `true`),
  once the page has said it can use the pack; otherwise `reason` is
  `some_failed` or `not_ready` and the pack stays incomplete, a refresh of
  a complete one included, until a later run finishes.
- `list()`, `get(id)`, `remove(id)`, `cancel(id)`, `freeSpace()`.
- `PhoenixKitOffline.person()`: the person the page was rendered for (its
  marker), or null. What a page keeps, counts or sends for offline use is
  that person's.
- `handle(section, fn)`: who keeps a section. Core registers `etcher`
  (`[{key, shapes}]` → `Etcher.offline.seed/2`, which never writes over
  changes the device has not sent).

### Media folders available offline

`PhoenixKit.Modules.Storage.OfflineFolders` builds a folder's manifest (the
pictures the person may see there, with the sizes the grid and the viewer
use, and each picture's drawing under the viewer's offline key
`file:<uuid>@<person>`, `MediaCanvasViewer.offline_key/2`),
served at `GET <prefix>/api/media/offline/folders/:uuid[?subfolders=1]` and
`…/:uuid/summary`. The manifest also names the folders it covers
(`folders`), each picture with its folder (`photos`) and where drawings go
back to (`shapes_url`, with `:uuid` for the picture).

### "Go offline" in the account menu

Offline comes to the interface page by page, through one menu item in both
account menus (`AccountMenu.go_offline_item/1`, rendered while
`PhoenixKit.Offline.available?/0`). It is rendered hidden and shown only on
a page that renders an element with `data-pk-offline-provider`; there it stays
greyed out with "Not available on this page yet" until that element's
`data-pk-offline-ready` is `"true"`. Pages that cannot use it never show it.
`phoenix_kit.js` checks this whenever a menu opens and after every LiveView
navigation. A click sends `pk:go-offline` on `window`, with
`detail.provider` the element; the provider does the rest. A new page that
learns to work offline renders a provider and listens for the event: the
item appears and becomes clickable there with no change to the menus.

Media's provider is the browser (`data-pk-offline-provider="media-folder"`),
ready while a folder is open. Its `MediaOffline` hook opens the dialog: the
count and size for the folder alone and with its subfolders. A choice over
the limits (Settings → Media: at most 300 photos and 1024 MB by default,
`storage_offline_max_files` / `storage_offline_max_mb`) is shown and
refused, here and on the server. The hook then:

1. fetches each picture's viewer as the page renders it
   (`?folder=…&file=…&edit=1`; `edit=1` opens it on the drawing layer instead of the
   burned copy, which only the server can switch) and keeps the viewer
   modal of each answer in the pack's `items`, and every page of each
   folder (`?folder=…&page=…`, at the page size on screen: under Auto the
   measured size, read from the page-size select's `data-per-page`). One
   that does not come back stops the download ("not ready", nothing
   stored), and so does a folder with more pages than `maxPages` (200): it
   is refused with its own message rather than kept up to the limit;
2. downloads the files;
3. asks the worker to keep the page with the admin bundle and the Fresco,
   Etcher and Tessera files (the pack's `confirm`: complete only if the
   worker kept all of it), and loads those libraries into the page.

It also shows progress, badges the folders this device keeps ("Offline")
and removes one. Needs the foundation switch; the setting
`storage_offline_folders` turns the offer off.

### The page, offline

`window.PhoenixKitOfflinePage` (admin bundle) keeps a Media page working
when the connection goes, with the same buttons in the same places. It
acts while the folder on screen is one this device keeps and either the
connection is not `online` (`pk:connection`) or the page is the worker's
kept copy (`pk-offline-copy`; `phoenix_kit.js` starts it then, until the
LiveView joins). The `MediaOffline` hook starts it on a connected page.

- An "Offline" mark beside the account menu (see "The mark" below). LiveView's own reconnecting
  notices (`#client-error`, `#server-error`) are hidden while it shows, and
  every `phx:page-loading-start` of its tries to reconnect is answered with
  `phx:page-loading-stop`, so the host's loading bar stays away.
- A kept page loaded at `?file=…` opens that picture.
- A click on a picture opens its kept viewer in an overlay outside the
  LiveView container. `Etcher.offline.mount(root, {annotate: true})` starts
  it with this device's shapes. Next/previous (the arrows, the arrow keys)
  follow the folder's kept pages in turn, so the last picture of a page
  steps on to the first of the next (the cards on screen when the picture
  is on no kept page); Escape, the close button and the backdrop close it.
- The pagination bar shows the folder's other kept pages in place; a page
  that was not kept needs a connection.
- Any other control that would ask the server says "This needs a
  connection" and does nothing. The account menu and the ⋮ menus still
  open.

The page never reloads, so the laser meter's Bluetooth link carries on from
one picture to the next. A viewer that was already open when the connection
went is the page's own, and Etcher's live layer keeps its changes itself.

Once the page is back (the connection `online`, or the kept copy's LiveView
joined), the mark goes and what was drawn is sent. Etcher's
`etcher:server-back` reload is cancelled while the page is offline. Each
picture goes through `Etcher.offline.sync(key, {fetch, save})`:

1. `GET <prefix>/api/media/offline/files/:file_uuid/shapes` reads the
   server's shapes and their `revision`.
2. They are merged three ways with this device's, as the online load does.
3. The result is written back with a `PUT` to the same path, with that
   `revision`. The list replaces the drawing, so the server
   (`OfflineFolders.save_shapes/4`) writes it only if the drawing is still
   at that revision (shapes, labels, comment counts), under a lock on the
   picture; otherwise `409` and nothing is written, and the page reads and
   merges again (three tries, then the changes stay on the device).
   A viewer's save does not take that lock: one that lands after the
   check is not undone, because the list is written against the shapes
   the check read (a shape missing from the list is deleted only if that
   read had it). A shape both change is the last writer's, as between
   two viewers.

Only the drawings of the person signed in are sent: the offline key names
the person (`file:<uuid>@<person>`), and a key of another account on this
browser, or one with no person (from 3.12 and before), is neither sent nor
counted. It stays on the device until the next logout, whose question
counts it.

A picture still open in the overlay is sent when it is closed. The server
writes the list as the viewer's `etcher:annotations-changed` does
(`MediaCanvasViewer.save_shapes/3`), only for a picture the person may draw
on (`annotation_row_writable?/2`, the library and the viewer rule).

Folders work offline too. The download keeps each folder's page (this
browser as `?folder=…` renders it): the folder itself, and with
"subfolders" every folder below it. A tap on a kept folder (its card, a
row, the tree, the breadcrumb) shows that page in place:

- The browser's children are replaced, except those LiveView leaves alone
  (`phx-update="ignore"`: the `MediaOffline` hook's element stays the
  same node).
- LiveView's own children are kept aside. Their hooks are still LiveView's
  and run again when it reconnects. A hook must not push from an element
  out of the page (`PageSizeAutoFit` checks `isConnected`).
- The URL gets a history entry written the way LiveView writes a patch
  (`type: "patch"`, its position), so LiveView's Back and Forward work
  over it later. LiveView's `href` follows the URL, so it joins in that
  folder.

Back and Forward while offline are answered from the kept pages, or refused
("needs a connection") for a folder that was not downloaded.
`phoenix_kit.js` registers its popstate listener before LiveView's
(`PhoenixKitInternals.popstateFirst`). A listener on `window` itself runs
in the order it was added, capture or not, and LiveView's would replace
the whole page.

When the socket opens again (`liveSocket.getSocket().onOpen`), LiveView's
own children go back before its join answers, and the join patches them
into the folder of the URL. If the server still does not answer, the kept
page is shown again after five seconds. A reload with no connection gets
the kept page under the folder's URL and shows the folder the URL names.

### The mark

One mark (`PhoenixKitOfflinePage`, `renderChip`) says where the page stands:

- "Offline", and "Offline · N to send" once pictures have been drawn on,
  while there is no connection;
- "N to send" online while some still wait (a send that failed);
- nothing online when all is sent: that the folder is kept is said by the
  account menu's Go offline item, not the header.

It sits in the header slot `AccountMenu.offline_status/1` renders beside the
account menu (`data-pk-offline-status`, `phx-update="ignore"`, in the admin
header and the user dashboard), so it is in the header's flow and a modal
covers it. While a picture is open offline it moves into the viewer, beside
its close button. A page with no slot gets it fixed beside the avatar. The
count is Etcher's `dirtyKeys()` of pictures (`file:` keys), refreshed every
three seconds while offline or a viewer is open; Etcher is not loaded for a
count alone unless it kept something.

The account menu's "Go offline" shows a check and "Ready offline. Downloaded
<when>." on a folder this device keeps (`PhoenixKitOfflinePage.keptSince/1`,
read by `goOfflineItems` in `phoenix_kit.js`). Choosing it again downloads
the folder again. The dialog's button is "Go offline" too.

### Thumbnails of what was drawn offline

Online, a drawing is burned into the picture's thumbnails when its viewer
closes (`AnnotationBurn`). Offline the same burn is made in the page: when a
picture's viewer closes or steps to the next one and its drawing differs from
the burn on file, the driver renders it (`burnCapturePlan` + `burnRender`,
from the largest size the device has, else the one on screen) and:

- shows it at once in every picture of the page showing that file (cards,
  rows, kept folder pages);
- keeps it in Cache Storage `pk-offline-burns:<person>`, so a reload with
  no connection still shows it (only to that person);
- uploads it with `burnUpload` once the drawing itself has been sent, and
  puts the server's new URLs in place.

A burn made from a smaller size than the largest is sent without its
fingerprint, so the next close online burns it again from the original.

Not yet offline: the other Media controls.

## Not there yet

- A `drain` helper with retries and a cross-tab lock.
