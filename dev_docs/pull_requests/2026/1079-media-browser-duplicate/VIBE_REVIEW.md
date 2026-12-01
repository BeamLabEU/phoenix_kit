# PR #1079 — Duplicate a file into another folder (Vibe review of the merged state)

Reviewed the merged PR #1079 (merge `b9cda5782` plus the follow-up `e47113a6a`)
against `main` at `b04ff2467`. Files: `media_browser.ex`, the browser/grid/list/
header templates, `media_browser_link_test.exs`, gettext, the core-components
guide.

## What I verified in the final state

- Event wiring: the three link events are in `@write_events` (readonly + the
  contributor gate apply), `@folder_action_events` (`folder_actions: false`
  refuses them) and `link_selected_to_folder` in `@selection_events` (a
  contributor's selection is checked against their own uploads). The
  `allow_link` guard clause refuses them when the opt-in is off, and
  `update/2` forces `allow_link` false in a picker, so a forged event in a
  picker is refused twice over.
- The gates that run before the handler cover what the event names: the
  library boundary (`foreign_reference?/2` checks the target folder's library),
  the restricted viewer (`invisible_folder_named?/4` via the params' uuids —
  the same treatment the move dialog's target gets), the contributor
  (`others_file?/2` on params + selection).
- `link_target/2` casts the target, requires `within_scope?/2` and a live
  folder, and maps `""` to the scope folder only when a scope exists; the
  template hides the top-level row for a link in an unscoped browser. Checked
  against `Storage`: `within_scope?/2` includes the scope itself, `attach_file_to_folder/3`
  refuses managed libraries, trashed targets and cross-library targets, and
  is idempotent (`on_conflict: :nothing`), and adopts a home-less file — which
  is exactly why `link_file_into/4` refuses those first.
- `files_shown_in_scope/2` walks the scope once (`folder_subtree_uuids(live: true)`)
  and reads links in one `folder_links_among/2` query; a file is "shown" when
  homed in the subtree or linked into one of its live folders.
- The post-merge fix `e47113a6a` is right: the handler reloads the selection
  from the database and applies `shown_only/2` (library + viewer visibility),
  and counts selected ids that match no row as `:failed` — the flash can no
  longer over- or under-count.
- Templates: the menu item is hidden for home-less files, in the trash view,
  under `readonly`/`folder_actions: false`; the dialog's title/hint/tree switch
  on `@move_action`; gettext msgids are in `default.pot` and all ten `.po` files.

## Findings

- **BUG - MEDIUM (fixed here):** the selection is client state, and every
  ingestion point except `prepare_link_file` (fixed by the Codex follow-up)
  put the raw param string into `selected_files`/`selected_folders` —
  `toggle_select`, `toggle_select_folder`, both `long_press_select` clauses,
  `prepare_move_file`, `prepare_move_folder`. A forged `toggle_select` with a
  malformed id then crashed the *next* selection write with
  `Ecto.Query.CastError` in `load_by_uuid/2` (`shown_selection/1` and the new
  `link_selected_to_folder` alike) — verified: the new move test fails on the
  pre-fix code with exactly that cast error in `media_browser.ex`'s
  `shown_selection/1`, and passes after. Fixed by casting at every ingestion
  point through one helper, `with_cast_uuid/5` (refuse + log
  "invalid file/folder uuid", the same wording the Codex fix established), and
  by cast-filtering in `load_by_uuid/2` so a stale entry can never reach the
  query. Tests: three new in `media_browser_link_test.exs` (malformed id in the
  selection is refused and the rest still links; malformed-only opens nothing;
  `prepare_move_file` refuses) and one in `media_browser_test.exs` (move path).
- **IMPROVEMENT - MEDIUM (fixed here):** `link_file_into/3` issued one
  `Storage.folder_link/2` query *per selected file* to detect
  "already there"; a 200-file selection meant 200 queries. The handler now
  reads the target's links to the whole selection in one
  `folder_links_among(files, [target])` query and passes the set down as
  `link_file_into/4`.
- **NITPICK (noted, not changed):** `close_move_modal` leaves `move_action` at
  `:link` after a Duplicate dialog is closed. Harmless — the modal is hidden
  and every open path (`open_move_modal`/`open_link_modal`) sets the action
  fresh before it renders — but resetting it in the close handler would be
  tidier.
- **NOTE (accepted):** a race between the already-linked check and
  `attach_file_to_folder/3` counts a concurrently added link as `:linked`
  (`on_conflict: :nothing` still answers `{:ok, _}`). Cosmetic flash count
  only; the link exists either way.

## Gate

- `mix precommit`: exit 0 — format-check, `compile --warnings-as-errors`,
  `deps.unlock --check-unused`, `test.compile`, `credo --strict` (no issues),
  dialyzer (PLT up to date, no warnings), JS tests 1097 passed / 0 failed.
- `mix test test/integration/phoenix_kit_web/components/`: 492 tests, 0
  failures (PostgreSQL at `postgres-test`). Targeted run of
  `media_browser_link_test.exs` + `media_browser_test.exs` +
  `modal_close_ask_test.exs`: 97 tests, 0 failures. The new move regression
  test was run against the pre-fix tree (stashed `media_browser.ex`) to confirm
  it catches the crash — it fails there with `Ecto.Query.CastError` from
  `shown_selection/1` — and passes with the fix.
- `mix test test/phoenix_kit_web` shows 8 failures, all in the OAuth DCR/CIMD
  suites asserting absolute `Client` row counts; the shared test database
  holds 6 stale committed `phoenix_kit_api_oauth_clients` rows. Reproduced
  identically on the pristine tree (changes stashed) — pre-existing
  environmental, unrelated to this PR (same class as the one recorded in the
  #1078 review).
