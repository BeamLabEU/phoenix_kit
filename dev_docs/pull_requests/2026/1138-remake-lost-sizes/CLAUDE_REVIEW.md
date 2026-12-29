# PR #1138: Fix a size with a row and no object never being made again

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The route is public, but the request needs a link that verifies, is remembered for five minutes per file, and leads to one unique job at the lowest priority. The job runs under the file lock and remakes only what every recorded bucket says it lacks, under a new key, so it cannot write over anything.

No problems found. The piling up of cancelled jobs is solved by #1152, which should go in with it.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
