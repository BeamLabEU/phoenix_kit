# PR #1122 review

- **Title:** Make core's automatic deletions opt-in
- **Author:** mdon (regular contributor)
- **Reviewed:** 2026-12-27, head `26e44e881`, merged onto `main` `cd973fcec` (with #1121) in a scratch worktree
- **Context:** second part of the split of #1118 (review: `../1118-sitemap-storage-indexnow-console/CLAUDE_REVIEW.md`)
- **Verdict:** the code is good to merge. D1 is a product decision and belongs to the maintainer.

## The findings of #1118 it answers

| Finding | Result |
|---|---|
| D1, clean-up stops on existing sites | Kept off everywhere, and announced by the updater, the doctor and the documentation. See below |
| M11, a trashed library counts against the quota with no way out | Fixed: the owner can delete it permanently |
| M12, a half-finished purge stays stuck | Fixed: the daily job finishes it whatever the switch says |

## Decision: D1

On upgrade, a site that deletes old records today stops doing so. The activity log and the failed sign-in records hold IP addresses, so a site that promises a retention period has to switch the clean-up on again itself.

The maintainer accepted this on 2026-12-27.

Four of the seven switches had no admin page (activity log, notifications, job runs, API approvals) and could only be set from a console on the running site. FIXED after the merge: Settings → General → Automatic cleanup (`Live.Settings.Cleanup`) has them, with its own form, and links to the pages that hold the other three.

## IMPROVEMENT - MEDIUM

### `mix phoenix_kit.update --migrate-only` did not show the notice - FIXED

Only the full update printed it, so a site deployed with `--migrate-only` stopped deleting without being told. It is now printed there too, while the repo is up. `--no-start` still does not print it; it already asks for a full update afterwards.

## NITPICK

- `storage/web/settings.ex`: the comment about the offline folders had ended up above the new `assign_prune_switches/1`. Moved back.

## Checked and found sound

- The switch is read uncached, and a failed read means "off".
- A purge asks `purge_due?/3` when the job is dispatched and again when it runs; a restore and a permanent delete take the same lock; only the owner can do it, and only from the trash.
- The retention number survives a save while its field is disabled.
- Expiring codes, tokens and sessions still expire.

## Merging

After #1121 the translation catalogues conflict. They were regenerated and the PR's 14 new texts carried over in each of the nine languages: no empty and no fuzzy entry. No other file conflicts.

## Checks

On the PR merged onto `main`, with the fixes:

- The PR's tests plus the update task's and the settings pages', with a database: 768 tests, 0 failures.
- Compile with warnings as errors, format, credo and dialyzer: pass.

**Not run:** the full suite (it runs once, on all the split PRs together), the JavaScript tests (no JavaScript changed) and a browser check of the new controls.
