# PR #1171: Add draggable_list form mode, keyboard moves and touch delay; in-date month names and translated AM/PM

- **Author:** Max (mdon)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge 244c83218
- **Verdict:** one real bug in the new form-mode code fixed (with a discriminating test), a keyboard event flood fixed, two doc inaccuracies fixed; everything else verified clean.

## Checked

- The three admin-hook lists agree exactly (44 = 44 = 44: `ADMIN_HOOKS` in phoenix_kit.js, the `PhoenixKitAdminHooks.*` assignments, the hardcoded list in admin_split.test.cjs) — independently re-extracted and compared; #1171 extended the existing SortableGrid hook, so no new stub was needed.
- CSP clean: no inline handlers in JS-built HTML (property assignment only), `injectStyles` goes through `adoptStyle` (host nonce), no new top-level section in phoenix_kit.js (untouched by the PR), no new `data-pk-*` handlers.
- Gettext: all 14 new msgids present in default.pot and all ten .po files with references matching the current line numbers (re-verified after this review's own edits with `mix gettext.extract --merge`).
- Dates: `format_date/2` with "F j, Y" keeps the standalone month (month before day → `:full`), in sync with the date field's read side; `format_time/2` stays English because the hook round-trips English AM/PM; the month names in ru/uk/pl/et/es/zh (and de/fr/it) are correct; no production caller of `Utils.Date.strftime/3` outside date.ex, and the PHP-format whitelist's only `%B` format is month-first, so the in-date auto rule changes no in-core output today.
- Existing lists unaffected: three in-core `<.draggable_list>` call sites, none uses the new options; the payload shape (`ordered_ids`, `moved_id`, scope, `from*`, target) is byte-equivalent to the old onEnd code; the new ArgumentError breaks no caller (all three pass `on_reorder`).

## Findings

### BUG - MEDIUM: a form→form cross-container move never notified the source form (fixed in 302aa422d)
In `reordered/3`, the `if (inputName)` branch retargets the moved item's input and dispatches `input`, which bubbles only through the *destination's* form; the `else if` branch (destination not form-mode) explicitly notifies the source through an input that stayed behind — proving source notification was considered necessary, but the both-form-mode case had no equivalent. The scenario is documented as supported (draggable_list.ex: an item dragged into another form-mode list of the same `group` takes that list's `input_name`), and the gap let the source's LiveView keep the item: its next render put the item back beside the destination's copy, posting under both input names on submit. Fixed by mirroring the existing branch: when the item brought its input (i.e. came from a form-mode list) and the move crosses containers, an input that stayed behind in the source dispatches `input` too (an emptied source has none left — the same documented limitation as the existing branch). Regression test added and proven to fail without the fix; the existing form→form test also gained the DOM-faithful splice (the fake DOM does not auto-remove a moved node).

### IMPROVEMENT - MEDIUM: no `event.repeat` guard on keyboard moves (fixed in 302aa422d)
A held arrow key autorepeats (~30/s); each repeat moved the item one place and pushed another event / fired another phx-change, against server handlers that write per event, while the docs promise "one place at a time". Fixed: a repeat is preventDefault-ed (no scroll) and ignored — placed after the keyTarget check so a held Tab still moves focus. Test proven to fail without the guard.

### NITPICK: `input_name` renders its inputs regardless of `draggable` (documented in 302aa422d)
`draggable={false} input_name="order[]"` posted a static order with no hook and no container wiring — undocumented and untested. Left as is (a list reordered by buttons or a server render legitimately posts the order it shows) and documented in the attr doc.

### NITPICK: `am_pm/1`'s doc claimed a case change it does not do (fixed in 302aa422d)
The doc said it returns what `strftime/3` writes for `%p` "upper-cased"; it returns the raw catalog translation (es "p. m.") and `Calendar.strftime` does the case transform. Doc corrected; gettext references refreshed after the line shift.

### Deferred (recorded)
- Two item enumerations coexist: `items()` (direct children, new) vs `reordered`'s deep `querySelectorAll` for `ordered_ids` (pre-existing) — a sortable list nested inside an item would leak nested ids on keyboard moves. Latent (no in-core nested lists; handlers filter defensively); changing the deep enumeration would alter the pre-existing drag payload, left alone.
- The other review's open IMPROVEMENT - MEDIUM (keyboard items have no accessible name/role/live region) remains open — it needs translated text and a live region, a change of its own, as the previous review judged.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests, the two new sortable-grid tests included).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
- Both new JS tests were proven to fail with the fix stashed (2 failures on the unfixed admin bundle).
