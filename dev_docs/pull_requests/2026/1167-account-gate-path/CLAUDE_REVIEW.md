# PR #1167: Add account_gate_path/1, the page that unblocks an account not admitted yet

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-31, head `0f7278906`
- **Verdict:** correct, no changes.

## Checked

- It asks the same private `account_gate/1` as the plugs and hooks, so a condition
  added there reaches hosts too. That function already takes a user or a scope.
- `nil` means "admitted" only: nobody signed in, `nil` and a deactivated user all get
  the sign-in page.
- `account_gate_ok?/1` now answers for a user; its caller in core passes a scope.
- The guide says that this is not a permission check.

## Findings

None.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
