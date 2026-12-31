# Re-review of the merged batch #1155 and #1165-#1171, 2026-12-31

The eight PRs merged and pushed at bac482e70, already reviewed once (CLAUDE_REVIEW.md in each PR's folder). This is an independent re-check: five read-only subagent reviews (one per PR group) plus the reviewer's own diff pass, with empirical `mix run` probes for the regex behavior and a discrimination check for every fix — each new test was proven to fail on the pre-fix code.

One review per PR is in `dev_docs/pull_requests/2026/{pr}-*/VIBE_REVIEW.md`. **Verdict:** the batch was largely sound — most claims verified — but the re-review found one real bug, three false-pass gaps in a security test helper, and a set of smaller hardening items. All fixed in **302aa422d**; the per-PR reviews in **8d393d897**. Four items are left open for the maintainer.

| PR | Title | Re-review result |
|---|---|---|
| #1155 | Leaf 0.18.3 | Correct; comment reworded; the `document_key` contract recorded for the sibling modules |
| #1165 | Magic-link registration setting kept on save | Fix correct and complete; the new test moved global settings without restoring them (fixed); a pre-existing snapshot overwrite recorded |
| #1166 | Referral code limit for unknown addresses | Correct, verified end-to-end; caller-level test added, guide sentence reworded |
| #1167 | account_gate_path/1 | Correct; one test title overclaimed plug parity (retitled); a pre-existing plug-side hole recorded |
| #1168 | OAuth connection on the API actor | Correct, no bugs; awaiting-grant fields test added |
| #1169 | CSP guide and nonce check | Core claims verified; three false-pass gaps in the helper fixed, guide host list completed |
| #1170 | Bar chart options, SortParams | Scale fix proven correct; tooltip-loss trap, SortParams nil-match and moduledoc example fixed; coexistence documented |
| #1171 | Draggable list options, month names | One real bug fixed (source form never notified on a form→form move); keyboard autorepeat fixed; docs corrected |

## Fixed in 302aa422d

- **#1171 BUG - MEDIUM:** a form→form cross-container move never notified the source form (the destination-not-form branch did), so the source LiveView kept the item and its next render posted it under both input names. Fixed by mirroring the existing branch; regression test proven to fail without the fix. Also: a held arrow key autorepeated moves (~30 events/s) — now one press, one place, with the guard placed so a held Tab still works.
- **#1169 IMPROVEMENT - MEDIUM ×3** (each confirmed by probe before fixing): script `type` matched whole-attribute instead of MIME essence, so `type="text/javascript; charset=utf-8"` and legacy JS types were never checked; `'strict-dynamic'` beside `'unsafe-inline'` was treated as allow-all for scripts; and a page over ~5 MB passed *unread* — the regex match limit fails as an empty scan (`Regex.scan` answers `[]`, the `match_limit:` keyword is ignored), and an 11 MB data block hid a real script after it. Fixed with essence matching against the full JS MIME list, a script-only `'strict-dynamic'` rule, and a 2 MB guard that raises with guidance. Plus: the guide's picture-host list completed (Twitter, Microsoft), a `List.last` safety comment, and six branch-pinning tests.
- **#1170 IMPROVEMENT - MEDIUM ×4:** an assign-passed `hover={true}` (line_chart's idiom) plus any enhanced option silently dropped all tooltips (titles now render unless `hover == :overlay`); SortParams' list lookup matched `nil == nil` (crafted params hit the first tuple field — now terms are compared directly); the moduledoc example dropped every other URL param (now merges); the live_sessions/SortParams coexistence documented instead of left to drift. Plus branch pins (format rescues, x_labels cut, map-param parse).
- **Smaller:** #1165 test restores the global settings it moves (a write can outlive its test's rollback through a concurrently-started settings cache); #1166 caller-level test for the `"unknown"` → shared-bucket link plus guide reword; #1167 test retitled (it built the scope by hand, so plug parity did not hold); #1168 awaiting-grant fields test; #1155 floor comment reworded; gettext references refreshed.

## Left open (maintainer decisions, detailed in the per-PR reviews)

- **Leaf 0.18.3's `document_key` contract** — core is unaffected (no Leaf hook in core templates), but `phoenix_kit_comments` / `phoenix_kit_publishing` editors that reuse one editor id across records must pass `document_key` or per-record ids, or they show the previous record's text. Confirm with the module authors.
- **Pre-existing:** the authorization settings form carries other pages' keys as hidden inputs bound to the mount-time snapshot, so saving it rewrites those keys — a concurrent admin's change on Users/General is silently reverted (#1165 review).
- **Pre-existing:** `Scope.for_user/2` sets `authenticated?: true` unconditionally and the gate plugs never check `is_active`, so a *host-built* scope of a deactivated user is admitted by the plugs while `account_gate_path/1` sends them to log-in (#1167 review). Kit-fetched scopes are safe.
- **Design:** whether `system.get_identity` should surface the new `oauth_grant_uuid` / `oauth_client_uuid` actor fields (#1168 review).
- Deferred nitpicks (bare tuple `:default`, round_scale extremes, unnamed `role="group"`, deep `ordered_ids` enumeration, keyboard-item a11y live region) are listed in the per-PR reviews.

## Runs

- `mix precommit`: passed — compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests (the two new sortable-grid tests included).
- Full `mix test`: 20,776 tests, 3 failures — all three terminal-detection tests in `test/mix/tasks/` that pass when stdin is a real non-terminal (14/14 verified with stdin from `/dev/null`). Run bounded (`PGPOOL=20 --max-cases 8`) on a fresh scratch database per the AGENTS.md shared-server note: at the default `max-cases 32` this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, and the shared `phoenix_kit_test` holds leftovers from earlier runs that fail clean-DB assertions.
- Not checked: a real browser; the sibling modules' Leaf editors (not in this repo); the other review's run claims were not repeated as-is — the gate was run fresh here.
