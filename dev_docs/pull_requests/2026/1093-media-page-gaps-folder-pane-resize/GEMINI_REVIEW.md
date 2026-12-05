# PR #1093 — Fix the stray gaps around the media page; closed folder pane takes no room, and its width can be dragged

**Author:** alexdont · **State:** merged as `68382db0b` (follow-up `45d9e31f4`) · **Reviewed:** 2026-12-05 at `45d9e31f4`

**Verdict:** Clean layout and UX improvement; the `modal-open` fix on the instant-viewer stand-in, the desktop `.drawer-side` border/shadow move, the `reopen_at` routing, and the clamped width persistence all hold up. Review found 2 medium bugs and 1 medium improvement, all fixed with tests.

## Checked, fine

- **Single reopen button invariant:** `header_folder_target/6` checks `current_folder` first, so `@current_folder` non-nil always implies `header_folder` non-nil; `reopen_at` (`:breadcrumb` / `:title` / `:strip`) and `header.html.heex`'s `:if={is_nil(header_folder) and assigns[:sidebar_dom_id]}` always render exactly one reopen button.
- **Instant-viewer `modal-open`:** Stand-in is `phx-update="ignore"`, so LiveView patches do not clear `modal-open` while open, and `_hide()` always removes it.
- **`PageSizeAutoFit` compatibility:** Resizing or collapsing the folder pane changes the width of the flex-1 scroll container, which `PageSizeAutoFit`'s `ResizeObserver` observes automatically.
- **Layout and translations:** `.drawer-side` carries border/shadow at `lg` while `<aside>` keeps them below `lg`; the new `"Drag to resize, double-click to reset"` msgid is present in `default.pot` and all 9 `.po` catalogues.

## Findings

### 1. BUG - MEDIUM — `reopen_button/1` leaves a stray whitespace gap before the `<h2>` title when the folder pane is open

- **Where:** `lib/phoenix_kit_web/components/folder_explorer.ex` (`reopen_button/1`)
- **Problem:** `reopen_button/1` wraps its `<button>` in `<span class={@class || "hidden lg:inline-flex"}>`, while the collapsed-state `hidden` class sits on the inner `<button>`. On `lg+` screens with the folder pane open, the outer `<span>` remains an atomic `display: inline-flex` box ahead of the heading text in `header.html.heex` (`<h2><.reopen_button ... /> Top level</h2>`). Because an atomic inline box precedes the newline, CSS white-space processing does not collapse the leading space before `"Top level"`, shifting the heading ~6px right of the files grid below it — undermining PR #1093's goal of aligning the plain header flush with the grid.
- **Fix applied:** Changed the default wrapper class to `"hidden lg:contents"`. Below `lg`, the `<span>` stays `display: none`; at `lg+`, `display: contents` generates no box of its own, so when the inner `<button>` is `hidden`, the leading whitespace collapses completely and the heading sits flush with the grid. Extended `test/phoenix_kit_web/components/folder_explorer_sidebar_toggle_test.exs`.

### 2. BUG - MEDIUM — Folder pane drag-resize ignores `pointerId`, lacks pointer capture, and drops prior `--pk-pane-w` on `pointercancel`

- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`[data-pk-pane-grip]` `pointerdown` listener)
- **Problem:**
  1. `onMove` and `onEnd` did not check `ev.pointerId === e.pointerId`, so a second touch/pen pointer could move or terminate an active resize drag.
  2. Without `setPointerCapture(e.pointerId)`, dragging across an `<iframe>` or outside the viewport could drop `pointermove`/`pointerup` and leave the drag stuck.
  3. On `pointercancel`, `holder.style.removeProperty("--pk-pane-w")` unconditionally removed `--pk-pane-w` instead of restoring its pre-drag value, so cancelling a second drag before a server patch (or in a consumer not re-rendering the inline fallback width) snapped back to the old fallback instead of the pre-drag width.
- **Fix applied:** Captured `e.pointerId` and called `grip.setPointerCapture(pointerId)` (guarded for synthetic/detached events, released on end), filtered `onMove`/`onEnd` by `pointerId`, and saved/restored the previous `--pk-pane-w` value on `pointercancel`. Added tests in `test/js/folder_pane_resize.test.cjs`.

### 3. IMPROVEMENT - MEDIUM — Forged `set_sidebar_width` still mutates a picker's in-memory `:sidebar_width`

- **Where:** `lib/phoenix_kit_web/components/media_browser.ex` (`handle_event("set_sidebar_width", ...)`)
- **Problem:** Pickers set `resizable={false}`, `load_sidebar_width/1` returns `nil`, and `persist_tree_state/1` is a no-op, yet `handle_event("set_sidebar_width", params, socket)` still assigned `:sidebar_width` on a picker socket — letting a forged event resize the picker's pane in memory.
- **Fix applied:** Added an early `%{assigns: %{picker: true}}` clause returning `{:noreply, socket}` (matching `change_per_page`), and asserted in `test/integration/phoenix_kit_web/components/media_browser_picker_test.exs` that the picker's pane stays at `240px`.

## Verification

On the tree with the fixes, 2026-12-05:

- `mix precommit`: exit 0 (`compile --warnings-as-errors`, `deps.unlock --check-unused`, `test.compile`, format check, `credo --strict` — 0 issues across 2371 files, `dialyzer`, 1401/1401 JS tests passing).
- PR #1093 Elixir unit and integration tests (`folder_explorer_sidebar_toggle_test.exs`, `media_browser_picker_test.exs`, `media_browser_test.exs`): all pass on PostgreSQL.
- `test/js/folder_pane_resize.test.cjs`: 6/6 pass (including the new pointer-capture, `pointerId` isolation, and `pointercancel` restore test).
