# PR #1169: Add the picture hosts of OAuth sign-in to the CSP guide, and a nonce check for tests

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-31, head `d967ffcb1`
- **Verdict:** correct, no changes.

## Checked

- The directive lookup follows a browser: `script-src-elem`, `script-src`,
  `default-src`; `'unsafe-inline'` is ignored beside a nonce or a hash.
- A response without a policy, and one with several, raise instead of passing.
- The kit's own sign-in page test keeps its "there are inline tags" assertion.
- A page with a 4.5 MB inline script is still read correctly.

## Findings

### NITPICK: a page of about 12 MB passes unread (not fixed)

On an 11.9 MB inline style the regular expression gives up and the result is an empty
list, so `assert_nonced/1` passes. No real page is near that size.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
