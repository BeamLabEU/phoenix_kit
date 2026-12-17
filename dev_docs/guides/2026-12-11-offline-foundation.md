# Offline foundation: what a module can use

Core groundwork for working with no connection. All of it is opt-in, and
nothing in core or any module uses it yet. Design, options and the review:
`dev_docs/plans/2026-12-11-offline-foundation.md`. Etcher's offline
annotating (`config :phoenix_kit, offline_annotations: true`,
`PhoenixKit.Offline.enabled?/0`) is separate and unchanged.

| Piece | Needs | Stores anything |
|---|---|---|
| Connection status | an attribute on the page | no |
| Unsent-work guard | `data-pk-unsent-guard` on an element | no |
| Browser outbox | `config :phoenix_kit, :offline, enabled: true` + the marker on the page | yes (IndexedDB) |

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

1. The host turns it on:

   ```elixir
   config :phoenix_kit, :offline,
     enabled: true,
     max_entries: 500,           # per namespace, per person
     max_entry_bytes: 1_000_000, # one entry as JSON text, UTF-8 bytes
     max_age_days: 30            # older entries are dropped when read
   ```

   `PhoenixKit.Offline.available?/0` says whether it is on.

2. The module's page renders the marker (nothing renders while off; core's
   layouts do not render it):

   ```heex
   <PhoenixKitWeb.Components.Core.OfflineMarker.offline_marker scope={@phoenix_kit_current_scope} />
   ```

   `anonymous` also gives a signed-out visitor the shared partition `anon`;
   the store must then be opened with `{anonymous: true}` too.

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
  pipeline). The worker takes the person from the last page the network
  answered and answers from kept copies only for them, and from none after
  an `anon` page. A page's own message never names the person.
- **Keeping a page.** On a page with the `OfflineMarker`
  (`data-pk-offline-sw` names the worker),
  `PhoenixKitOffline.worker.keepPage(extraUrls)` registers the worker and has
  it keep the page and its own scripts and styles in `pk-shell:<person>`.
  With no connection the page opens from there, marked
  `<meta name="pk-offline-copy">`; it is the page's dead render, so a
  LiveView page needs JavaScript of its own to work from local data.
- **Downloads (packs).** A cache named `pk-pack:<person>:<pack>` holding a
  file under `<origin>/__pk_file__/<uuid>/<variant>` (header `x-pk-v`: the
  file's version, the `v` of its URL) answers that file's URL whatever its
  token, at once while the version matches. Write the cache from the page,
  then call `PhoenixKitOffline.worker.packsChanged()`.
- Requests the worker does not hold go on to Etcher's part unchanged. Offline,
  a navigation gets the page kept at exactly that URL, then Etcher's copy of
  exactly that URL (a viewer), then the page kept under that path.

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
  next run fetches only what is still missing; a pack is `complete` once
  every file is in.
- `list()`, `get(id)`, `remove(id)`, `cancel(id)`, `freeSpace()`.
- `handle(section, fn)`: who keeps a section. Core registers `etcher`
  (`[{key, shapes}]` → `Etcher.offline.seed/2`, which never writes over
  changes the device has not sent).

### Media folders available offline

`PhoenixKit.Modules.Storage.OfflineFolders` builds a folder's manifest (the
pictures the person may see there, with the sizes the grid and the viewer
use, and each picture's drawing under the viewer's offline key `file:<uuid>`),
served at `GET <prefix>/api/media/offline/folders/:uuid[?subfolders=1]` and
`…/:uuid/summary`. The media browser offers "Make available offline" in the
folder menus and in ⋯ for the folder on screen: a dialog with the count and
size for the folder alone and with its subfolders; a choice over the limits
(Settings → Media: at most 300 photos and 1024 MB by default,
`storage_offline_max_files` / `storage_offline_max_mb`) is shown and
refused, here and on the server. The `MediaOffline` hook downloads, shows
progress, badges the folders this device keeps ("Offline") and removes one.
Needs the foundation switch; the setting `storage_offline_folders` turns
the offer off.

### The offline field view

With no connection, the media page is answered from the worker's kept copy
(`pk-offline-copy`). `phoenix_kit.js` (`bootOfflineField`) then loads the
admin bundle, and `window.PhoenixKitOfflineField` takes over the page. The
download keeps the admin bundle and the Fresco, Etcher and Tessera files
with the page, so the field view has everything it needs offline.

What it shows comes from the pack's `items`, kept with the pack
(`PhoenixKitOffline.packs.items(id)`):

- the folders this device keeps;
- each folder's pictures, as cards;
- one picture at a time, with next/previous.

Each item carries its drawing surface as HTML: `MediaCanvasViewer.field_shell/2`
renders the viewer's canvas, layer and zoom ladder, without the image tool.
`Etcher.offline.mount(root, {annotate: true})` starts the surface in Annotate
with this device's shapes, and `unmount` stops it before the next picture.
The page never reloads, so the laser meter's Bluetooth link carries on from
one picture to the next.

What is drawn stays in Etcher's `docs` store. The view sends it once the
server answers: on `online`, on Etcher's `etcher:server-back` (cancelled, so
Etcher does not reload), and on a 15-second check. Each picture goes through
`Etcher.offline.sync(key, {fetch, save})`:

1. `GET <prefix>/api/media/offline/files/:file_uuid/shapes` reads the
   server's shapes.
2. They are merged three ways with this device's, as the online load does.
3. The result is written back with a `PUT` to the same path.

The server writes the list as the viewer's `etcher:annotations-changed`
does (`MediaCanvasViewer.save_shapes/3`), only for a picture the person may
draw on (`annotation_row_writable?/2`, the library and the viewer rule).

## Not there yet
- A `drain` helper with retries and a cross-tab lock.
