# PR #1093 — Fix the stray gaps around the media page; closed folder pane takes no room, and its width can be dragged

**Author:** alexdont · **State:** merged as `68382db0b` (PR head `2a8a046f0`, one commit) · **Reviewed:** 2026-12-05, merged locally onto `main` at `dac7e79fb`

**Verdict:** sound. No bug found. Each piece was read to the code it relies on: the
reopen button is always reachable when the pane is closed, the saved width is clamped on
the server and is never written from a picker, and the `modal-open` change is safe under
the stand-in's `phx-update="ignore"`. Two things were missing and are added here: a JS test
for the drag listeners (finding 1), and the AGENTS.md rule about the gutter, which the PR
breaks on purpose without updating it (finding 2). Three smaller points are left on record.

**Run on the merged tree:** `test/phoenix_kit_web/components` plus the media browser and
picker integration tests on a scratch database (only `:requires_createrole` excluded):
14 doctests, 2209 tests, 0 failures. JS: 1398 pass, the new test's 5 included. `mix precommit`
passes.

## What was checked and holds

- **The pane can always be opened again.** The browser template picks `reopen_at` from the
  same inputs the header uses for `header_folder` (`header_folder_target/6`). With
  `current_folder` set, the breadcrumb is rendered (`:if={@current_folder}`), and the header's
  `header_folder` is that folder, so the title gets no button. With no folder and no
  `header_folder`, the header always renders and `show_title` is true, so the title gets the
  button. With only a scope folder, `header_folder` is the scope folder, and the strip stays.
  Exactly one reopen button appears in each case. Its breakpoint (`hidden lg:inline-flex`)
  matches the explorer's default `class`, which the media browser does not override.
- **The width on the server.** `sidebar_width/1` accepts only an integer or an
  all-digit string, clamps it to `160..560`, and turns anything else (including `"0"` from the
  double click) into `nil`, the default. `persist_tree_state/1` has a picker clause that writes
  nothing, so a forged `set_sidebar_width` in a picker saves nothing. The picker test
  covers this. The new event names no file or folder, so the library-access recheck and the
  readonly/picker guards have nothing to refuse. It is a view preference, like
  `toggle_sidebar`.
- **`modal-open` on the instant-viewer stand-in.** The stand-in is `phx-update="ignore"`.
  LiveView then merges only `data-*` attributes into it, so a patch never removes the class
  the hook adds while it shows (the same reason its inline `display` already survives).
  `_hide` is the only way it closes, and it removes the class. The handover to the real
  viewer (`.modal-open` darkness swap) is unchanged.
- **`JS.ignore_attributes(["style"])`** on the explorer wrapper keeps `--pk-pane-w` across
  patches. The wrapper's id does not depend on `sidebar_rev`, so it survives a collapse
  toggle. `ignore_attributes` is available on the LiveView floor in `mix.exs` (1.1.34).
- **The layout change.** Border and shadow move from the `<aside>` to `.drawer-side`, only
  at `lg`. Below `lg` the aside keeps both. The desktop "menu closed" rule translates the
  whole `.drawer-side` by `-100%`, so the border goes with it. The compact rail rules target
  `.pk-sidebar` and its children, not the border.
- **Translations.** The one new msgid is in `default.pot` and the nine `.po` files, all
  translated.

## Findings

### 1. IMPROVEMENT - MEDIUM — the drag listeners had no test

- **Where:** `priv/static/assets/phoenix_kit_admin.js`, the `[data-pk-pane-grip]`
  `pointerdown` and `dblclick` document listeners.
- **Problem:** the PR tests the server half (the event, the clamp, the saved field) and the
  markup, but no test runs the JS that produces the width. A broken clamp, a listener left on
  the window after release, or a save on a cancelled drag would have passed the suite.
- **Fix applied:** `test/js/folder_pane_resize.test.cjs`, on the shared fake page
  (`support/pk_env.cjs`, both bundles loaded). It covers five things. A drag sets
  `--pk-pane-w` and saves only on release, with `phx-value-width` and the grip's `data-save`.
  The width stays within `data-min`/`data-max` and half the window. The window listeners are
  removed on release. A press with no movement, a `pointercancel` (which also clears the
  property) and a non-primary button save nothing. A double click clears the property and
  saves `0`. With no `liveSocket`, nothing throws.

### 2. IMPROVEMENT - MEDIUM — AGENTS.md still said to keep the content column's gutter

- **Where:** `AGENTS.md`, "daisyUI version": "the FolderExplorer tree and the MediaBrowser
  content column. Leave those in place."
- **Problem:** the PR drops `[scrollbar-gutter:stable]` from the content column when the
  browser fills the page, on the client's request, and asks in its description for that to be
  reviewed. Left as it was, the rule contradicted the code, and the next agent following it
  would put the gutter back and bring back the double empty strip.
- **Fix applied:** the rule now names the exception. Embedded browsers and pickers keep the
  gutter. A `fill_height` browser reserves none, because the root's gutter already stands
  beside it (#1093). **The trade-off itself is the maintainer's call:** where scrollbars take
  room, the full-page column reflows by one scrollbar width when a folder's list starts or
  stops scrolling. If that is not wanted, the one-line condition in `browser.html.heex` and
  this sentence go back together.

### 3. NITPICK — the reopen button scrolls away with the title (left)

- The title and the breadcrumb are inside the files column's scroll container. With a long
  list (a fixed page size rather than Auto), the button that opens the pane again scrolls out
  of view. The old 40px strip was always visible. Scrolling back to the top is enough, and the
  Auto page size of #1084 fits the list to the screen, so this is left as designed.

### 4. NITPICK — two tabs can undo each other's width (left)

- `persist_tree_state/1` writes the whole tree state from the socket's assigns. A tab loaded
  before another tab saved a width will drop that width (`put_or_drop/3`) on its next folder
  expand or collapse. The collapse preference and the expanded folders already behave this
  way: last writer wins for the whole tree state. Not worth a merge step for a view
  preference.

### 5. NITPICK — the grip is mouse-first (left)

- It is 6px wide (`w-1.5`) and `aria-hidden`, with no keyboard equivalent. On a touch screen
  it is hard to hit. The PR says touch dragging was not checked in a browser. The default width
  is fine without it, so it stays an enhancement.
