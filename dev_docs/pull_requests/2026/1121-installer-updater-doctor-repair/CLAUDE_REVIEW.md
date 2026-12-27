# PR #1121 review

- **Title:** Fix installer, updater, doctor and repair issues from site upgrades
- **Author:** mdon (regular contributor)
- **Reviewed:** 2026-12-27, head `b04473192`, merged onto `main` `8b017da1b` in a scratch worktree
- **Context:** first part of the split of #1118 (review: `../1118-sitemap-storage-indexnow-console/CLAUDE_REVIEW.md`)
- **Verdict:** good to merge. Two problems found, both fixed in the commit that adds this file.

## The findings of #1118 it answers

| Finding | Result |
|---|---|
| M3, `update --prefix X` overwrites the configured prefix | Fixed for the configuration. The run itself still went on, see below |
| M4, exit 0 when a module's version cannot be read | Fixed, in the full update and in `--migrate-only` |
| L9, a failed second read reported as a concurrent migration | Fixed, with its own message |

## BUG - MEDIUM

### A mistyped `--prefix` still ran the update against the empty schema (read) - FIXED

`phoenix_kit.update.ex`. The configuration is now left alone, but the update continued. `assert_core_caught_up/1` accepts "not installed", so with `--yes` the run went on to write and run the feature modules' migrations for the mistyped schema, and left those files in the host's migrations. Without feature modules it ended with "updated successfully" and exit 0. `main` does the same.

**Fix:** a `--prefix` that differs from the configured one, with no installation there, is refused before anything is written, in all three modes (full, `--no-start`, `--migrate-only`). A flag repeating the configured prefix still goes on, because a fresh database is installed by the host's own migrations. An unreachable or unreadable database is not refused here. `installed?:` in `PrefixConfig` stays as the second guard.

## BUG - LOW

### Debug logs were not held off in `doctor` and `modules` (reproduced) - FIXED

`install/task_logs.ex`. `quiet/1` set only the running level. Mix has not started the Logger application when a task begins, and starting it sets the level from `config :logger` again, so a host at `:debug` got its query log back. Reproduced in a small project: `:info` before `app.start`, `:debug` after it. `status` starts applications one by one and the same can happen there.

**Fix:** the configured level is changed for the length of the task too, and restored. Test: `task_logs_test.exs`.

## NITPICK

- `mix phoenix_kit.update --help` still said `--force` is "Useful for regenerating migrations" under the new "No effect" line. Removed.
- Not changed: on a host with no Oban configuration, the first pass writes a new Oban block with the flag's prefix before the database can be asked. After a mistyped flag that `prefix:` has to be corrected by hand. The refusal says the first pass's configuration was written.

## Checked and found sound

- `TouchedFiles`: nested runs, a raising run, symlinks, large files, the file limit.
- Core's own router leaving out the host's `on_mount` hooks, and the recompile check that matches it.
- Repair: a failed query is never read as "not installed" or "no comment"; no statement timeout.
- `installer_only?/1`, "ahead of code" in status and update, `--force`, the prefix format, the schema name in the user statistics query, the doctor's crontab check.

## Checks

On the PR merged onto `main`, with the fixes:

- The PR's own tests plus `test/phoenix_kit/install`, `test/mix/tasks` and `test/phoenix_kit/migrations/repair`, with a database: 24 doctests, 1,345 tests, 0 failures.
- Compile with warnings as errors, format, credo and dialyzer: pass.

**Not run:** the full suite (stopped part-way; it runs once, on all the split PRs together), the JavaScript tests (no JavaScript changed) and a real host upgrade. Two request-size tests (`api_body_guard_endpoint_test.exs`, `public_api_end_to_end_test.exs`) fail here as they do on `main`; #1123 fixes them.
