# PR #1159: Fix Activity.log closing the connection after a rollback

- **Author:** Tim (timujinne)
- **Reviewed:** 2026-12-30, head `3531f9714`
- **Verdict:** correct; merged with one small improvement.

## What it does

`Activity.log/1` and `log_many/2` ask whether the surrounding transaction still
takes queries before they send the insert. After a nested rollback they send
nothing, log a warning and return `{:error, :rollback}`. Before, the insert made
DBConnection close the connection.

## Checked

- **The question costs no query.** `DBConnection.transaction/3` on a connection
  already in a transaction runs the function and reads the holder's status
  (`conclude/2`). It sends no `BEGIN` or savepoint. On a live transaction it
  leaves the status alone, so it cannot fail the caller's transaction.
- **After a failed SQL statement** the holder's status is still `:ok`, so the
  insert is sent and the database's error comes back, as the docs say.
- **Outside a transaction** `in_transaction?/0` is false and nothing changes.
- **Callers.** Those in core and in the module checkouts that read the result
  match `{:ok, _}` and take anything else as a failure, or ignore it. None
  matches on `%Ecto.Changeset{}`.

## Findings

### IMPROVEMENT - MEDIUM: the warning did not say which entry was lost (fixed)

The warning is the only trace of an entry that is not stored, often a refused
attempt that someone wanted on record. It named no action. It now carries the
action for `log/1` and the number of entries for `log_many/2`, and no other value
from the entry. The tests assert both.

### NITPICK: the module guide did not mention the new answer (fixed)

`dev_docs/guides/2026-09-11-activity-feed.md` now says that an entry logged
inside a failed transaction is not kept, and to log a refused attempt after the
outer transaction.

## Runs

- Full suite in five parts beside the gate: 20,671 tests, 5 failures, all from
  the load on the machine (`FileHashTest` and `PackageContentsTest` over 60 s, a
  cancelled query in `AuthAdminLayoutHookTest`, a time ratio in `MarkdownTest`,
  a rate-limit window in `IntegrationFormAwsRegionTest`). Those five files and
  the activity tests, run again: 210 tests, 0 failures.
- `mix precommit`: passed.
- Not run: tests tagged `:requires_createrole`, and the suites of the modules.
