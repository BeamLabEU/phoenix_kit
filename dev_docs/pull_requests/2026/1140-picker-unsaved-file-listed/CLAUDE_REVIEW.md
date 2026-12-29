# PR #1140: Fix the upload panel listing an unsaved file as uploaded

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The picker lists the file through the new `refused` rows. They come before the live entries, and carry an error, which the script reads before anything else about a row, so the "registered again" rule of #1141 (a row fallen back to 0%) does not take a refused row for a saved file.

No problems found.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
