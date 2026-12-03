# PR #1086 — Add Duplicate to the Media page and make the folder dialog resizable

**Author:** timujinne · **Branch:** `feat/media-duplicate-media-page` · **Reviewed:** 2026-12-03 at `e6ee5fb8c` (base `f183bba9a`)

**Verdict:** Well-structured and carefully gated across permissions, views, and translations; merged (resolving trivial merge conflicts with #1084 in `browser.html.heex` and gettext files) and followed up with fixes for 2 high bugs, 1 test bug, and expanded test coverage.

## Checked, fine

- **Permissions & runtime config:** `Live.Users.Media` reads `:media_allow_link` at runtime (`== true`), follows `viewer_uuid` across `handle_params` / `render_patch` library switches, and withholds Duplicate from restricted viewers, viewers of shared libraries, and managed hidden libraries.
- **Cross-library & file-state gates:** Homeless, trashed, system-managed, and foreign-library targets are hidden in grid/list/stacks menus and refused server-side.
- **Resizable dialog & Escape:** `<.resizable_modal>` routes `close_move_modal` cleanly back to the LiveComponent; `phx-window-keydown` suppresses `exit_select_mode` while the folder dialog is open; `autofocus` lands safely on Cancel.
- **Translations:** `"No folders yet"` is present across `default.pot` and all locales, and refusal flashes reuse existing msgids.

## Findings

### 1. BUG - HIGH — Removing library access while the folder dialog is open trapped Cancel / Escape
- **Where:** `lib/phoenix_kit_web/components/media_browser.ex` (`library_access_allowed == false` guard)
- **Problem:** `"close_move_modal"` was refused alongside mutating events, leaving `show_move_modal: true` while the top-layer `<dialog>` closed locally and re-opened on the next patch.
- **Fix applied:** Dismissed cleanly via `dismiss_move_modal(socket)` when `event == "close_move_modal"` (without logging a refusal or flashing an error), with an integration test in `media_browser_link_test.exs`.

### 2. BUG - HIGH — Switching `folder_actions: false` while the folder dialog is open silently refused commits
- **Where:** `lib/phoenix_kit_web/components/media_browser.ex` (`@folder_action_events` guard)
- **Problem:** Picking a destination folder after `folder_actions` turned off left the dialog stuck open with no flash, inconsistent with `readonly`, `allow_link: false`, and removed library access.
- **Fix applied:** Routed through `close_refused_dialog(socket, event, gettext("That action is not available."))`, with an integration test covering both Move and Duplicate.

### 3. BUG - MEDIUM (Test) — Stale flash reused across loop iterations and component-assign flash inspection
- **Where:** `test/integration/phoenix_kit_web/components/media_browser_link_test.exs`
- **Problem:** The contributor refusal test reused one LiveView across two loop iterations (where LiveView retains prior `@flash`), and `flash(view)` read component assigns instead of the rendered page.
- **Fix applied:** Rendered `@flash` in `Host.render/1` (`#host-flash`) and asserted against rendered page HTML, opened a fresh view per iteration in the contributor refusal test, and asserted `"Folder not found"` in the cross-library test.

### 4. IMPROVEMENT - HIGH — Missing test coverage for scoped empty tree, Media page user libraries, and managed hidden libraries
- **Where:** `test/integration/phoenix_kit_web/components/media_browser_link_test.exs`, `test/integration/phoenix_kit_web/live/users/media_duplicate_test.exs`
- **Fix applied:**
  - Added a scoped browser test with no subfolders asserting the scope folder target (`phx-value-folder-uuid=""`) is shown and `#files-move-no-folders` is hidden (closing the 1 uncaught mutation from the author's review).
  - Added Media page integration tests for user libraries (`/admin/media/my/:slug` & `/admin/media/my/:uuid`) covering owner switching from `/admin/media`, contributor (own vs other's file), viewer (`readonly`), and a managed hidden system library.

### 5. IMPROVEMENT - MEDIUM — Reset `:move_action` to `:move` in `dismiss_move_modal/1`
- **Where:** `lib/phoenix_kit_web/components/media_browser.ex` (`dismiss_move_modal/1`)
- **Fix applied:** Added `|> assign(:move_action, :move)` for symmetric cleanup with `link_selected_to_folder`.

### 6. NITPICK — Minor markup & deferred focus note
- Added explicit `type="button"` to the top-level folder target and Cancel buttons in `lib/phoenix_kit_web/components/media_browser/browser.html.heex`.
- **Deferred:** Focus returning to `<body>` after dismissing a conditional `<dialog>` is structural to LiveView unmounting `<.resizable_modal>` and belongs in `PkDialog` if prioritized later.
