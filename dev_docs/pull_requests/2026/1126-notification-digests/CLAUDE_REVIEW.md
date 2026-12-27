# PR #1126: notification digests for fanned-out recipients, V243 (part of the split of #1118)

- Author: mdon
- Reviewed: 2026-12-27, merged onto `main` at `dc5937bfa` in a scratch worktree
- Head: `7a8086728`

Verdict: sound. No defect found, no code changed.

## Findings of the #1118 review that belong here

- **L2** (a recipient row carried the entry's time, so a late one was never counted): fixed. The row carries the time it is written.
- **L3** (unticking a type switched a paused channel back on): fixed. Only a newly ticked type, or "Turn back on", ends the pause.

## Migration V243

- One new table, `phoenix_kit_activity_recipients`, with foreign keys that cascade from the entry and the user. Nothing existing is changed, no backfill.
- Upgraded two databases that stood at V242 (filled by the test suite's setup, not a copy of a real site). Both ended at 243 with the expected columns.
- The prefix, down-and-up, chain hash and table-ownership tests pass.
- It takes the number 243 that the sitemap had in #1118. The sitemap's migration must be renumbered when it returns.

## Checked and found sound

- A digest counts from schedule tick to schedule tick, not from the moment the job runs, so a late run leaves no gap.
- Nobody is counted twice: the entry's own target gets no row, and a channel that delivers at once gets none.
- `Push.lock_pending/2` closes the race between queuing a notice and the job that collects them. Both sides take the lock first in their transaction.
- "Turn back on" checks the channel key against the channels shown, and changes only the person's own settings.

## Not changed (known, named in the PR)

- A row committed in the instant after its window was read is missed. Targeted entries have the same gap.
- Switching from a digest to immediate in the middle of a window drops what was waiting for that digest.

## To know before the release

Run `mix phoenix_kit.update` before the new code serves traffic: without the table, digests of every user fail (Oban retries them) and digest rows of fanned-out events are lost with a warning in the log.

## Checks

1,215 tests and 11 doctests (migrations, notifications, activity, prefix): 0 failures, 1 excluded. Compile with warnings as errors, format, credo and dialyzer pass. Catalogues: the 2 new texts are translated in all 9 languages, 0 fuzzy. The full suite runs once, on all the split PRs together.
