# PR #1145: Fix failed saves listed as uploaded or blamed on a missing bucket

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The reason comes from `describe_upload_failure/1`, the words the upload problems panel already uses. The unused messages left all ten catalogues.

No problems found.

### Known limit

- The media browser's own panel still counts such a file as uploaded, beside the error flash.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
