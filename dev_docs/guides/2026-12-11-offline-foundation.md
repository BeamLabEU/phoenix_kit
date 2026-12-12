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
unsent entries: a module that queues work should tell the person before
they sign out. The mark carries a short tag of its writer, so a tab that
was open before anything was written refuses (`signed_out`) once another
person wrote. If local storage is available, a completed wipe also changes
`localStorage["pk_offline_wipe"]`. This value contains no account details.
It tells an idle tab that missed both cookie changes to refuse further writes
until reloaded. If a session is revoked or expires elsewhere, the data stays
partitioned until the next logout on the device.

## Not there yet

- Opening a page with no connection (an app-shell service worker): designed
  in the plan, not built. A site has one service worker per scope, and
  Etcher's already holds `/`; do not register another.
- A `drain` helper with retries and a cross-tab lock.
- Wiping Etcher's offline data at logout (see the plan's Risks).
