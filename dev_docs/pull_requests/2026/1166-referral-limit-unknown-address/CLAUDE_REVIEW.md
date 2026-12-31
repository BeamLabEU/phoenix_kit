# PR #1166: Fix one referral code limit shared by every visitor without a known address

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-31, head `d2866871d`
- **Verdict:** correct, no changes.

## Checked

- **The bug.** `extract_from_socket/1` answers `"unknown"`, which the old clause took
  for an address: 20 attempts a minute for all such visitors together.
- **Guessing stays bounded.** The shared bucket is 300 an hour; the old one allowed
  1200 an hour. It is counted for `nil` too, which used to pass unlimited.
- `charge_global/3` treats `nil` as "off", as for the other site-wide limits.
- A known address takes its own bucket and never the shared one.

## Findings

None. Known and documented by the PR: someone can use up the shared 300 and block
codes for the other unknown visitors until the hour ends. The counter has no row in
Settings -> Authorization -> Abuse protection.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
