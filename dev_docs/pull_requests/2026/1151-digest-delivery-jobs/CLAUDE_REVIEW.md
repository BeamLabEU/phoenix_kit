# PR #1151: Fix digests lost or sent twice

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

A job per recipient, type and channel, unique for as long as its row exists; the in-app row has a key per window and is looked for among read and dismissed rows too, which the unique index does not cover. A sweep run again queues and posts nothing twice. A database failure is no longer read as "nothing linked".

No problems found.

### For the release notes

- Hosts whose Oban Pruner deletes finished jobs within a day can get a digest twice when a sweep repeats; `mix phoenix_kit.doctor` now warns.
- Rolling deploys: an old node cannot run the new job (it is retried).

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
