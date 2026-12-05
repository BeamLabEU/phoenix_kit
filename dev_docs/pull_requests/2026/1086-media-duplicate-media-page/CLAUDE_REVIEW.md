# PR #1086 — Add Duplicate to the Media page and make the folder dialog resizable

**Author:** timujinne · **State:** merged at `0141ceea3` · **Reviewed:** 2026-12-05 at `4762ffc15`, after the Gemini, Mistral and Codex rounds

**Verdict:** no new defect. The server refuses everything the markup hides, in the right order,
and the dialog's move to the top layer is handled. The guide now says how the Media page turns
Duplicate on (finding 1).

Run at this head on a scratch database (only `:requires_createrole` excluded):
`media_browser_link_test`, `media_duplicate_test` and the rest of the browser's tests with
`test/phoenix_kit_web/components`: 2100 tests and 14 doctests, 0 failures.

## Findings

### 1. NITPICK — the switch was documented only in two moduledocs

- **Where:** `dev_docs/guides/2026-09-11-core-components.md`, "Duplicate".
- **Fix applied:** the paragraph now says that the Media page passes `allow_link` only with
  `config :phoenix_kit, media_allow_link: true`, read at runtime, and never to a restricted
  viewer of a site library.

### 2. NITPICK (not changed) — the switch is application config, not a setting

- **Where:** `lib/phoenix_kit_web/live/users/media.ex`.
- Turning Duplicate on for the Media page takes a config change and a restart, and it is one
  answer for the whole installation. Comparable switches (the role switcher, notifications) are
  settings an Owner changes on a page. Nothing is hardcoded, so `AGENTS.md`'s "Design for every
  installation" is met; whether this one should become a setting is the maintainer's call.

## Checked, fine

- **The order of the gates.** A forged `link_selected_to_folder` passes, in this order, the
  library-access recheck, `folder_actions`, the picker, `allow_link`, the restricted viewer, the
  contributor's own files and the library boundary before its handler runs. The handler then
  checks the target is a live folder of the scope and that each file is shown there.
- **A refusal is visible.** The dialog is a `<dialog>` in the top layer now and would cover a
  flash. Every refusal that commits the dialog closes it first; the two that have no flash of
  their own say "That action is not available."
- **The dialog costs nothing while closed.** `<.resizable_modal>` renders its content only while
  `show` is true, so the folder tree is not in the page twice.
- **Escape.** While the dialog is open the window's Escape binding for select mode is off, so one
  key closes the dialog and keeps the selection.
- **The Media page follows the library.** `allow_link` is recomputed in `handle_params/3` from
  `viewer_uuid`, so switching from a user library to a site library a restricted viewer sees
  takes the menu entry away.
- **Storage rules.** Linking goes through `Storage` (same library only, managed libraries
  refused, never `link_copy/3`). The removal guard is not involved: nothing disappears.
