# PR #1149: Fix the leftovers of failed saves and say in the row why

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

`{:postpone, {:error, _}}` removes only the name that call made. No caller in the packages keeps a path after that answer. The removed `handle_progress/3` and `cancel_upload` of the media browser have no caller left.

No problems found.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
