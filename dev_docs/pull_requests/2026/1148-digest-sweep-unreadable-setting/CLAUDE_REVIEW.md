# PR #1148: Fix one unreadable notification setting stopping the digest sweep

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

Each channel is read under its own guard. `ChannelConfig.all_for/1`, the one read outside it, skips anything that is not a map.

No problems found. #1151 rebuilds this sweep; the guards carry over.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
