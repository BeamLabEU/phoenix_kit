# PR #1139: Fix the organization page putting an old tax rate back over the billing one

**Author:** timujinne
**Reviewer:** Claude
**Date:** 2026-12-29
**Verdict:** good to merge

## Review

Billing and ecommerce read `billing_default_tax_rate`; no sibling package reads the tax keys of `company_info` or calls `CountryData.get_tax_config/0`, so making billing the only source changes no document. The form writes only what differs from what it showed, in one batch, and the old keys are dropped under the row lock after it succeeded.

No problems found.

### For the release notes

- A site whose rate was only ever in `company_info` now shows 0 and "tax off", with a notice naming the earlier value. Its invoices were already made that way, but its admin should check the rate after updating.

## Verification

Reviewed and tested as part of all 18 open PRs merged together (#1135, #1138–#1154), not on its own head: 20,452 tests, 0 failures (34 skipped, one excluded for a missing database role); `mix precommit` passes; 1,765 JS tests pass. Not opened in a browser. Summary: `dev_docs/reviews/2026-12-29-uploads-digests-oban/CLAUDE_REVIEW.md`.
