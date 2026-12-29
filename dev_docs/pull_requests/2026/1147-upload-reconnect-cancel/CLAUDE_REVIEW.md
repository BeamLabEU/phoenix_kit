# PR #1147: Fix uploads stuck or sent against a cancel around a dropped connection

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

Files stopped before their entry appeared are remembered by key and forgotten after the grace period, so a file LiveView refused does not hold a place for good.

### NITPICK — a comment had come apart from its function (fixed)

`_awaited` was inserted between `next` and the comment describing `next`, in both bundles. Moved back; no change to the code.

### Known limits (stated in the PR)

- A cancel at the very moment of the drop can still save the file, and a drop can still save one twice. Both happen on `main` too.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
