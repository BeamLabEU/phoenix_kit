# PR #1168: Add the OAuth connection and its application to the API actor

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-31, head `180ff0118`
- **Verdict:** correct, no changes.

## Checked

- Both places that build an actor from a connection's hidden key fill the fields
  (`OAuth.Tokens.verify/2`, `Confirm.live_actor/1`), from the grant already read: no
  new query.
- A missing grant still waits for approval (`Grants.awaiting?(nil)`), and gives no client.
- The fields are not used in any access decision, and no document served without a
  key shows them.
- The guide tells modules on an older core to read them with `Map.get/2`.

## Findings

None.

## Runs

With the eight PRs of this batch (#1155, #1165 to #1171) merged together:

- Full suite in five parts: 20,763 tests. Two sitemap tests failed because parts
  running side by side write to one folder; their files pass on their own.
- `mix precommit`: passed, 1789 JavaScript tests included.
- Not checked: a real browser.
