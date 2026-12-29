# PR #1153: Fix unique jobs failing on an Oban schema older than v14

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

Core's written-out states equal the old defaults less `:suspended`. The generated step does nothing on a database already there, and a deploy (`--migrate-only`) writes no file for one.

### NITPICK — `AGENTS.md` still described the old behaviour (fixed)

It said that every unique insert fails under Oban 2.24. It now says which do, and that a unique worker writes its states out.

### IMPROVEMENT - MEDIUM — nine jobs of other packages still use the default states (not in this repository)

automation (`tick`), billing (subscription renewal, dunning, order and invoice events), bookings (`ical_sync`), console (`watchdog`, `prune`), customer_support (`unconfirmed_cleanup`). On an old Oban schema their inserts still fail, and a cron one takes that minute's other jobs with it, until the host runs the step `mix phoenix_kit.update` writes. Worth writing the states out in each package's next release.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
