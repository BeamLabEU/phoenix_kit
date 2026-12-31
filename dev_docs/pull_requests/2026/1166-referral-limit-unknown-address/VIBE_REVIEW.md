# PR #1166: Fix one referral code limit shared by every visitor without a known address

- **Author:** Tim (timujinne)
- **Reviewer:** Mistral Vibe (re-review of the merged work)
- **Reviewed:** 2026-12-31, merge a39cdc624
- **Verdict:** correct; the central claim verified end-to-end; a caller-level test added and the guide sentence reworded.

## Checked

- The trigger fires on every kit surface: registration.ex, magic_link_registration.ex and referral_gate.ex all assign `IpAddress.extract_from_socket/1` in mount, which answers a binary ("unknown" at worst), so `rate_limit_check/1`'s binary guard passes it into the limiter; oauth.ex feeds `extract_from_conn/1` (also never nil). A host omitting `:ip_address` gets no limit — documented in the limiter moduledoc.
- A known address never spends the shared bucket (charged only `auth:referral_validation:ip:<net>`); `charge_global/3` treats nil as off, the same as every other site-wide cap; the old behavior (20/min shared by all unknowns, nil unlimited) is gone: 300/h shared now.
- The limiter runs before the code lookup (referrals.ex), and both callers enforce the error: the signup validator answers "Too many attempts", the OAuth path parks the account.
- The Abuse-protection overview deliberately lists no referral row (`@overview_actions` has five actions; the generic row shape would not fit — no `_ip_limit` keys), and `request_limit_label/1` matches 5=5.

## Findings

### IMPROVEMENT - MEDIUM: no caller-level test for the link the fix lives on (fixed in 302aa422d)
The limiter-level branch was well tested, but nothing exercised `Referrals.validate_for_signup(…, ip_address: "unknown")` → the binary guard → the shared bucket. A future edit mapping "unknown" to the no-limit clause would re-open unthrottled code-space guessing with zero failures. Added to rate_limiter_test.exs's site-wide cap describe (async: false, env restored): under the cap a wrong code is refused as a wrong code, over it as too many attempts, and a known address keeps its own answer. Proven to fail against the pre-#1166 limiter.

### NITPICK: the guide sentence read as "the cap only logs" (fixed in 302aa422d)
"except the one of referral code checks: reaching that one is only logged, as an error" contradicted the next sentence ("A whole-site cap refuses everyone") — the cap does refuse; what is only logged is the *surface* (the overview lists no row; the error log line is the notice). Reworded in guides/integration.md.

## Runs

- `mix precommit`: passed (compile warnings-as-errors, `deps.unlock --check-unused`, `test.compile`, format, credo --strict, dialyzer, 1791 JavaScript tests).
- Full `mix test` on a fresh scratch database (the shared `phoenix_kit_test` holds leftovers from earlier runs and fails ~1900 clean-DB assertions): 20,776 tests, 3 failures — all three terminal-detection tests in test/mix/tasks/ that pass when stdin is a real non-terminal (14/14 verified with stdin from /dev/null); at the default max-cases 32 this shared Postgres flakes ~1900 tests, 1887 of which pass on re-run, so the suite was run bounded (PGPOOL=20 --max-cases 8) on a fresh database per the AGENTS.md shared-server note.
