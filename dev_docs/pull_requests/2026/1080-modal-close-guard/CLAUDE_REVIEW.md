# PR #1080 — `close_guard={:ask}` (Claude review)

**Author:** timujinne · **Merged:** 2026-12-01 (`11e223495`; follow-up `b04ff2467` by Codex) ·
**Reviewed:** the state on `main` at `01df96dcd`.

Checked by reading and with the node tests against stub dialogs; no real browser was used.

## Verdict

No way found to lose a guarded form silently through the guarded paths, and existing modals
keep their behaviour. One regression from the Codex follow-up and one gap, both fixed here.

## Findings

- **BUG - MEDIUM (fixed; regression of `b04ff2467`).** `escapeBoundIn/2` returned as soon as
  the focused field had any `phx-keydown`, with the answer for that field alone. (a) A field
  bound to another key (`phx-key="Enter"`) hid an open list's
  `phx-window-keydown … phx-key="escape"`: one Escape closed the list and opened "Unsaved
  changes" on top — the case the PR's own test covers, but only for a field with no binding.
  (b) A field with `phx-keydown` and no `phx-key` hears every key, Escape included, and the
  question opened while the server handled the key: the double action that follow-up set out to
  remove. Now the field answers only when it takes Escape (bound to it, or to every key);
  otherwise the window bindings are looked at as before. Two tests in `close_ask.test.cjs`.
- **IMPROVEMENT - MEDIUM (fixed in part).** `:ask` counts trusted events only, so a value a kit
  widget sets by script was not the person's input: a mouse pick in a single-value
  `SearchPicker`, then Escape, closed the dialog with no question. The picker's own event
  (`_pkPickerSynthetic`) now counts (`byPerson/1`). Not covered, and now said in the `unsaved`
  attribute's doc, which is the way to count them: an upload fed by script and a draft restored
  by `PkDialogDraft`.

## Not changed, on record

- **NITPICK.** Holding Escape makes the question open, answer "stay" and open again
  (`_onKeydown` does not look at `e.repeat`).
- **NITPICK.** `MentionInput` with its list open but empty closes on Escape without
  `preventDefault`, so a dirty `:ask` dialog asks on the same key.
- **NITPICK.** `confirm_modal` with an `id` now renders `#<id>-cancel` / `#<id>-confirm`; no
  collision in core, a host with its own such id would see a duplicate.
- **Needs a real browser.** Escape that only dismisses a native popup (a `<select>` list,
  autofill, a date picker) may still reach the document handler; a second close request without
  a key (Android back) cannot be refused by the platform — the code pushes `on_close` then, so
  the server at least agrees with the page; a page-level `phx-window-keydown` Escape binding
  outside the dialog closes it from the server, past the guard.
- **Docs.** `resizable_modal`'s two attributes had no `doc:`; the render test's moduledoc said
  the question is rendered inside the dialog. Both corrected.

## Checked and found to hold

- The whole feature sits in the first section of `phoenix_kit.js` (behind
  `PhoenixKitInitialized`); its document listener is added in `mounted()` and removed in
  `destroyed()`, so a second load of the bundle installs nothing twice.
- No inline handler, no bundle-made `<style>`/`<script>`, no new hook, no scrollbar-gutter
  compensation.
- Server-driven closes (`data-show`, `pk:dialog-close`, `destroyed()`) take the question with
  them; "Close without saving" pushes `on_close` once; the question sits under
  `phx-update="ignore"`; state is per dialog element.
- "Dirty" is a latch cleared on every open, every close and `pk:dialog-saved`; a value the
  server patches in raises no event and is not counted.
- The four msgids are in all ten catalogs.
