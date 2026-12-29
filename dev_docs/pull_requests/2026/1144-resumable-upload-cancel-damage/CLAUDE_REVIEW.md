# PR #1144: Fix a resumable upload damaged by a cancel while a chunk is written

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

Writing, removing and handing over take one lock; the callback runs outside it over a hard link. The nested lock in `hand_over/2` → `release/1` is taken by the same process under the same id, which `:global` allows. The agent dock, the one caller in the packages that reads the path after `{:postpone, path}`, keeps working: the name stays until the later consume releases it, and that removes the partial file too.

No problems found.

### Note

- This is data damage in released versions (3.4.0–3.14.1): worth its own changelog line. Files already stored damaged are not found.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
