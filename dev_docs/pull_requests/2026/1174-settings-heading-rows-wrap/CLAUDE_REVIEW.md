# PR #1174: Fix the settings page scrolling sideways on a phone in some languages

- **Author:** timujinne
- **Reviewed:** 2027-01-01, head `162208ca8`
- **Verdict:** good, no changes.

## Checked

- All four rows with a button beside the heading wrap: email, password, notifications and
  integrations. The other `justify-between` rows of the component are list items, not
  headings, and no other component of the settings pages has such a heading row.
- On a wide screen nothing moves: the gaps only apply where the row has no free space.
- The test finds the rows by structure (a heading followed by a button) and counts them
  against the sections, so a row that stops matching fails it and is not skipped.

## Findings

None.

## Runs

With #1173 and its fixes merged together:

- Full suite in four parts, each in its own copy of the tree with its own database:
  20,834 tests, 34 skipped, 1 failure. `file_hash_test.exs:44` ran past its 60 second
  limit. It reads a 3 MB file one byte at a time, the machine was at a load of about 200
  from other work, and neither PR touches that code. It timed out again alone under the
  same load, and passed in 81 seconds with a longer limit.
- `mix precommit`: passed, 1805 JavaScript tests included.
- Not checked here: a real browser. The author measured the page at 390px in Chromium.
