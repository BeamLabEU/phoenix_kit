# PR #1079 — Duplicate in the media browser (Claude review)

**Author:** timujinne · **Merged:** 2026-12-01 (`b9cda5782`; follow-ups `e47113a6a` by Codex,
`01df96dcd` by Vibe) · **Reviewed:** the state on `main` at `01df96dcd`.

## Verdict

The feature keeps the storage rules. One claim of the last follow-up did not hold and is fixed
here.

## Findings

- **BUG - MEDIUM (fixed).** `01df96dcd` says ids are cast at every door into the selection.
  `click_file` in selection mode was not one of them: it put the raw `file-uuid` into
  `selected_files` (`do_toggle_file/2`), and two readers send the selection into a query uncast —
  the own-files gate (`others_file?/2`, before `link_selected_to_folder`, move, trash, restore
  of a selection) and `download_selected`. A forged `click_file` with a malformed id, then any
  of those, raised `Ecto.Query.CastError` and took the page down (the forger's own page, the
  same class Vibe recorded for `toggle_select`). A real uuid in another spelling (upper case)
  was stored next to its canonical form and Duplicate then reported a phantom "not duplicated".
  Fixed at both ends: `click_file` goes through `with_cast_uuid/5`, and the two readers (and
  `load_by_uuid/2`) share `cast_uuids/1`, so nothing of a selection reaches a query uncast.
  Test: "a click in selection mode casts the id as toggle_select does" in
  `media_browser_link_test.exs`.

## Checked and found to hold

- **Off means off.** The three link events are refused unless `allow_link == true`, a picker
  forces it false, `folder_actions: false` and `readonly` refuse them too, and a managed library
  forces read-only.
- **Restricted viewer.** The guard clause runs first: `prepare_link_file` is checked on the file
  it names, `link_selected_to_folder` on the target folder, and the selection is filtered by
  `shown_only/2` (`Storage.viewer_can_see_file?/2`) in the handler.
- **Libraries and managed libraries.** Only `Storage.attach_file_to_folder/3` writes the link;
  it starts with `Libraries.check_managed/2` and refuses `:other_library`. No `FolderLink` is
  inserted by hand.
- **System-managed, trashed and home-less files** are refused before any write.
- **Removal guard.** Duplicate removes nothing; removing a duplicate is an unlink, which
  `removal_plan/2` rightly does not ask the host about, and the file's last home still does.
- **Counts and flash**, the reset of selection and dialog, markup (no form, no inline handler,
  no hardcoded path) and the seven msgids in all ten catalogs.
- The Codex and Vibe fixes (`prepare_link_file` cast, missing rows counted, one
  `folder_links_among/2` query, `load_by_uuid/2` filter).

## Not changed, on record

- **NITPICK.** `link_selected_to_folder` and `prepare_link_file` have no clause for an event
  without its key, like `move_selected_to_folder` before them: a forged event raises
  `FunctionClauseError` on the forger's own page. Consistent with the rest of the component;
  worth one sweep over all events rather than two more clauses here.
- **Test gaps** (behaviour reads right, nothing pins it at the LiveView level): a target folder
  of another library, a forged link event in a managed-library browser, `allow_link` withdrawn
  while the dialog is open.
