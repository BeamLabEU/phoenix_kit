# PR #1170: Add bar_chart readout, axis and keyboard options, and SortParams for sort headers

- **Author:** Max (mdon)
- **Reviewer:** Mistral Vibe (re-review of the merged work, including the post-merge scale fix bac482e70)
- **Reviewed:** 2026-12-31, merge 496144b96
- **Verdict:** the scale fix is correct (independently proven); the PR itself is good; one silent-tooltip trap fixed, SortParams hardened, untested branches pinned, the live_sessions coexistence documented.

## Checked

- The `round_scale/4` fix (bac482e70): `v_min`/`v_max` always bracket zero (bar_geometry clamps both), so `lo == hi` now fires only for the all-zero domain; every all-negative series ends at `hi = 0` instead of the old empty band above zero. Hand-traced across whole/fraction/zero/tiny/huge/mixed-sign/all-negative inputs; the regression test asserts the exact figures.
- Without the new options `bar_chart` renders the old template; SortParams never makes an atom from a param (no `to_atom` anywhere; proven with `String.to_existing_atom` raising); list/map params fall back safely.
- No XSS in the new markup (HEEx escaping throughout; style percentages from rounded floats only); no inline handlers, no new scripts; tooltips are pure CSS; keyboard stops skip zero bars; the plain path is untouched.

## Findings

### IMPROVEMENT - MEDIUM: an assign-passed `hover` that is not `:native` silently dropped all tooltips (fixed in 302aa422d)
bar_chart had no `hover` attr before this PR — titles were unconditional. The PR made them conditional on `@hover == :native` in the enhanced template, so a host passing line_chart's `hover={true}` idiom through an assign (no compile-time values check) together with any enhanced option got no `<title>` and no overlay columns: all tooltips gone, silently. Fixed: titles render unless `hover == :overlay` (the old unconditional behavior for every other value), the attr doc states the fallback, and a test pins it — proven to fail on the pre-fix template.

### IMPROVEMENT - MEDIUM: SortParams' `lookup/3` matched nil == nil (fixed in 302aa422d)
The list-fields clause compared `key(&1) == key` with no nil guard, so a crafted list/map param matched the first nameless (tuple) field, and two distinct tuple fields were indistinguishable — the map clause already guards this correctly. Fixed: when the value has no name key, compare the terms directly (a tuple field held in assigns matches its own tuple; a crafted param names no field). Tests proven to fail on the old clause.

### IMPROVEMENT - MEDIUM: the moduledoc example dropped every other URL param (fixed in 302aa422d)
The copy-paste template for list LiveViews patched to the sort params alone, silently resetting a search or a page on every header click — the exact anti-pattern the repo's own UrlState moduledoc warns about. The example now merges `to_params/2` into the current query.

### IMPROVEMENT - MEDIUM: SortParams has no call sites; the one existing sort header keeps a divergent hand-rolled implementation (documented, not migrated)
`Live.Users.LiveSessions` sorts through `UrlState` (URL keys `sort`/`dir`, an unknown column resetting to the default) while SortParams leaves the sort unchanged and defaults to `sort_by`/`sort_dir`. Migrating live_sessions would change its published URL shape and click behavior for no visible gain, so the two are now documented as deliberately coexisting in the core-components guide, with the merge-not-replace rule stated. A future migration stays a deliberate decision.

### IMPROVEMENT - MEDIUM: new branches with no test (fixed in 302aa422d)
Pinned: `axis_label`'s rescue (an `x_format` that raises falls back to the label), `display/2`'s rescue (a raising `y_format` falls back to the plain figure), an `x_labels` list longer than the bars (cut, not only padded), focusable with native titles kept, and `parse/3` with a map param against map fields.

### Deferred (recorded)
- A bare tuple `:default` (e.g. `default: {:ext, "7"}`) is silently misparsed as `{field, dir}` — documented behavior ("a tuple field is always given as `{field, dir}`"; the default is the caller's own and unchecked), left as is.
- `round_scale` precision at extreme inputs (integers ≥ 2^53, spans < 1e-10, the 1e-9 span floor) — cosmetic, extreme only.
- `role="group"` with no accessible name when `aria_label` is nil — minor; the listitems are named.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
