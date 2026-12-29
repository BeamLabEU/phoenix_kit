# PR #1152: Fix lost-sizes jobs piling up while a storage does not answer

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The job snoozes instead of cancelling. Its age is counted from `inserted_at`, which a snooze does not move, so it does end within the day; the fixed `backoff/1` keeps Oban's attempt count, which older versions raise on a snooze, from stretching a retry.

No problems found.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
