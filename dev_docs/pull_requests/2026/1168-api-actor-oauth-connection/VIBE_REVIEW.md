# PR #1168: Add the OAuth connection and its application to the API actor

- **Author:** Tim (timujinne)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge 768942d6e
- **Verdict:** correct; no bugs found; one test gap closed.

## Checked

- Both hidden-key actor builders fill the fields — `OAuth.Tokens.verify/2` → `narrow/2` (grant from the single join query) and `Confirm.live_actor/1` → `mark_connection` (renamed from `mark_awaiting`; its `Grants.get` replaces the identical pre-PR read, so no new query). No third builder exists: `Keys.verify/2` refuses hidden keys, the approvals path goes through `Confirm.live_actor`, session/anonymous actors leave the fields nil.
- A missing grant still waits (`Grants.awaiting?(nil)` → true, fail-closed) and gives no client; the dangling-grant test pins it.
- No access decision reads the new fields (executor, approvals, access, connections, rate_limit, auth, mcp all read); hidden rows stay out of every listing/count/rotation/revoke query; no public document serializes the actor.
- The guide's `Map.get/2` advice for older cores and the "newer than core 3.14.1" wording are accurate.

## Findings

### NITPICK: no test pinned the fields on a waiting grant's token path (fixed in 302aa422d)
The setup seeded approved grants only; a regression dropping the fields only on the awaiting branch of `narrow/2` would go unnoticed. Added a test with `seed_grant!(scope, approved?: false)` asserting `awaiting_approval`, `oauth_grant_uuid` and `oauth_client_uuid` together.

### NITPICK: `system.get_identity` does not surface the fields (deferred)
Core's own identity tool cannot tell an OAuth caller which client/grant it is, though that is the PR's stated purpose ("a tool that logs or tells apart the applications that call it"). Module tools can already read `ctx.actor`; whether core's identity tool should expose the fields is a design decision, left to the maintainer.

### Review-claim nuance
"from the grant already read" is exact for `Tokens.verify/2` but not for `Confirm.live_actor/1`, which reads the grant itself (as pre-PR `mark_awaiting` did) — no *new* query, but not "already read".

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
