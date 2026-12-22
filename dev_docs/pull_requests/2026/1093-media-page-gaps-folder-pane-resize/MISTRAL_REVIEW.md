# PR #1093 — Fix the stray gaps around the media page; closed folder pane takes no room, and its width can be dragged

**Author:** mdon · **State:** merged at `68382db0b` (PR commit `2a8a046f0`) · **Reviewed:**
2026-12-22 by Mistral Vibe (at HEAD)

**Verdict:** the earlier reviews' findings are verified fixed at HEAD (`reopen_button/1`
is `hidden lg:contents`; the drag has a pointerId filter, `setPointerCapture` and a
pointercancel restore of the prior `--pk-pane-w`, pinned by six tests; the picker clauses
on `set_sidebar_width`, `load_sidebar_width` and `persist_tree_state` are in place;
listener hygiene is clean — document-level, installed once under the
`PhoenixKitAdminLoaded` guard, delegated via `closest()`, per-drag window listeners
removed on release/cancel). One unrecorded defect found and fixed: the headline feature,
the width persisting, silently never happened on a default host.

## Findings

### 1. BUG - MEDIUM — the width save depended on `window.liveSocket`, which nothing sets (fixed)
- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`savePaneWidth`), the grip in
  `lib/phoenix_kit_web/components/folder_explorer.ex`
- **Problem:** the save ran the grip's `data-save` (`JS.push`) through
  `window.liveSocket.execJS`. PhoenixKit never assigns `window.liveSocket` (both bundles
  only read it), the install wiring tells hosts only the hooks spread, and the default
  Phoenix `app.js` (`let liveSocket = new LiveSocket(...)`) does not set the global
  either. On such a host the drag resized visually for the session but the release save
  and the double-click reset silently no-opped — the width reset on every reload, and
  the entire server half (`set_sidebar_width` + clamp + persist) was unreachable. The
  PR's own test had to inject the socket by hand and pinned the no-socket case as
  "saves nothing, without an error"; both earlier reviews checked only that nothing
  throws, not that real pages expose the socket.
- **Fix applied:** the explorer now renders a hidden save button of its own
  (`data-pk-pane-save`, `phx-click="set_sidebar_width"`, `phx-target={@myself}`) next to
  the grip, and `savePaneWidth` sets its `phx-value-width` and clicks it — LiveView's
  own delegated listener pushes the event, so the save works with no global at all. A
  real click on the grip still saves nothing (the button, not the grip, carries the
  `phx-click`). The `data-save` + `window.liveSocket` path remains as the fallback for a
  stale bundle/DOM pair.
- **Tests:** `test/js/folder_pane_resize.test.cjs` rewritten for the button (8 tests):
  the save goes through the button with no `window.liveSocket`; the fallback still
  serves a stale pair; with no button and no socket the drag resizes and saves nothing
  without an error; all prior drag/cancel/capture assertions kept.
