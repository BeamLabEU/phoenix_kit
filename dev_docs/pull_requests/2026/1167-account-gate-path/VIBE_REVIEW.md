# PR #1167: Add account_gate_path/1, the page that unblocks an account not admitted yet

- **Author:** Tim (timujinne)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge 01dddb6a8
- **Verdict:** correct; one test title overclaimed plug parity (retitled); a pre-existing plug-side hole recorded for the maintainer.

## Checked

- `account_gate_path/1` asks the same private `account_gate/1` as all five `on_mount` hooks and the four plugs (caller list verified exhaustive); `account_gate/1` returns only `:ok` or `{:halt, kind, message, path}`, and both are matched.
- nil / anonymous / `%Scope{}` / deactivated all answer the sign-in page, never nil — so nil always means "admitted"; `account_gate_ok?/1` agrees with `is_nil(path)` for every subject form (user and scope).
- The redirect targets are fixed internal literals ("/users/confirm", "/users/referral", "/users/log-in") through `Routes.path/1`; no user input reaches them, so `Routes.local_path?/1` is not in play. The guide example matches the code and disclaims permission checking.
- `account_gate_ok?/1` now answers for a `%User{}` (the old `Scope.authenticated?/1` catch-all made it false for users); the one production caller passes a scope.

## Findings

### NITPICK: the deactivated-user test overclaimed plug parity (fixed in 302aa422d)
"a deactivated user is not signed in, as for the plugs" builds the scope by hand (`Scope.for_user/2`), and for that construction the plugs do NOT drop the user — see below. Retitled to assert only the path functions' own answer, with a comment pointing at the distinction.

### IMPROVEMENT - MEDIUM: pre-existing plug-side hole for host-built scopes (recorded, not fixed)
`Scope.for_user/2` sets `authenticated?: true` unconditionally — no `is_active` check (contrast `Scope.user_active?/1`) — and `enforce_account_gate/2` never checks `is_active` either. The kit's fetch plugs nil out inactive users first, so kit-fetched scopes are safe; but a host that builds a scope by hand from a deactivated user is admitted by `require_authenticated_scope` while `account_gate_path/1` sends them to log-in. The hole predates #1167 (the old `account_gate_ok?/1` had it via `Scope.authenticated?/1`); the PR's direction is strictly stricter. Closing it means changing `Scope.for_user/2` or the gate plugs — a maintainer decision, recorded here rather than slipped into a review fix.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
