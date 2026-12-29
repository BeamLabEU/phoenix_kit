# PR #1135: Fix the media picker crashing on a video or audio filter, and the filter doing nothing

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The upload is allowed once with `accept: :any`; the type is enforced by a `:validator` and again in `handle_progress/3`. A locked type binds every file; the browser's tag matters only in an unlocked picker, where the user may choose any type anyway, so a forged tag gains nothing. The filter kept in the process dictionary is keyed by the component, and is written on each update and filter change, before the validator can read it.

No problems found.

### Note

- On LiveView before 1.2.14 there is no `:validator`: an off-type file is refused only at its first progress report. The PR says so.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
