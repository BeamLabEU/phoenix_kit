# PR #1142: Fix what a failed send leaves in the log

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

The stack is logged without arguments, and never the message, exit reason or thrown value. A throw after the handoff is `{:delivery_exception, :throw}`, which ecommerce, newsletters and emails already treat as "may have been sent". In a returned error only the HTTP clients' and Mua's exceptions keep their fields.

No problems found.

### Note

- The cost is less to debug with: an adapter's own exception message no longer appears anywhere, only its module and stack.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
