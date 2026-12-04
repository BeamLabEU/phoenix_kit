# PR #1086 — Add Duplicate to the Media page and make the folder dialog resizable

**Author:** timujinne · **State:** merged at `0141ceea3`, review fixes at `de974cc75` · **Re-reviewed:** 2026-12-03 at `de974cc75` by Mistral Vibe (second pass)

**Verdict:** all six findings of the first pass (`GEMINI_REVIEW.md`) are present at HEAD —
the `close_move_modal` dismissal on lost library access, the `close_refused_dialog/3` route
for `folder_actions`/`allow_link`/readonly refusals, the `#host-flash` test host, the
`dismiss_move_modal/1` `:move_action` reset, the scoped-empty-tree and Media-page tests.
No new bug-level issues; two small robustness fixes applied in this pass.

## Findings

### 1. NITPICK — the dialog-commit events crashed on a params map naming no folder
- **Where:** `lib/phoenix_kit_web/components/media_browser.ex` (`toggle_move_folder`,
  `move_selected_to_folder`, `link_selected_to_folder`)
- **Problem:** each had only a readonly-guard and a `%{"folder-uuid" => ...}` clause (move
  also the legacy `"folder_uuid"` one), so a forged/hand-fired event with neither key raised
  `FunctionClauseError` and remounted the LiveView.
- **Fix applied:** a catch-all clause per event now logs `"... refused — no folder named"`
  via the existing `log_refused/3`, after the specific clauses so the generic gates
  (library access, `folder_actions`, `allow_link`, viewer boundary) still run first.
  Integration test added in `media_browser_link_test.exs` (fires all three with `%{}`,
  asserts the log, the dialog state, and that nothing moved or linked).

### 2. NITPICK — a completed move did not reset `:move_action`
- **Where:** `media_browser.ex`, `move_selected_to_folder` (`folder-uuid` clause)
- **Problem:** the success pipe cleared `show_move_modal` but left `:move_action` at
  `:link` when a Duplicate had just committed through the same dialog; `link_selected_to_folder`
  and `dismiss_move_modal/1` both reset it.
- **Fix applied:** `|> assign(:move_action, :move)` added to the move commit pipe; asserted
  in the existing "Move dialog still moves after a Duplicate…" integration test.

### 3. NITPICK (noted, no fix needed) — the `already_linked` pre-read races two rapid commits
- **Where:** `link_selected_to_folder`
- The count-then-insert is not atomic, so two simultaneous commits can both report `:linked`
  instead of `:already_there`. The insert itself is `on_conflict: :nothing` and the DB stays
  correct; only the flash wording can be off. Left as is.

## Checked, fine

- Storage landmines: Duplicate goes through `Storage.attach_file_to_folder/3` /
  `link_file_into/4` (same-library link path; refuses `:other_library`, managed via
  `Libraries.check_managed`, trashed targets, `system_managed` and homeless files
  server-side). `link_copy/3` correctly unused. Removal guard untouched.
- Gates order: `foreign_reference?/2`, the `viewer_uuid` first-clause boundary, and
  `own_files_only` all run before the link handlers; cross-library/hidden/out-of-scope
  targets refused and tested.
- Gettext: all new msgids in `default.pot` + 10 locales with per-locale plural counts; no
  phx-change form in the dialog without an id; URLs via `Routes.path/1`; CSP clean.
- Tests at HEAD: `media_browser_link_test` 54/54, `media_duplicate_test` 8/8,
  no-folders translations test, `test/phoenix_kit_web/components/` 1938 green,
  full `test/js` 1363/1363, `mix compile --warnings-as-errors` clean in both envs.
