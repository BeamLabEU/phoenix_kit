# PR #1076 — recheck after the merge (`29c6d63a6`, fixes `4393fedf3` and `2926e9bb0`)

Rechecked `PhoenixKit.ObanCrons`, the crontab splice, and the five fixes
described in `CLAUDE_REVIEW.md`. `oban_crons_test.exs` and
`oban_cron_switched_off_test.exs` pass (the cron half of the 102-test run).

## Confirmed

The five fixes are in the code and do what that review says.

- `confirmed_off?/3` runs the settings probe after every `enabled?/0` that
  returned `false`. A raise or exit from that probe ends in `switched_off/2`'s
  `rescue`/`catch`, and nothing is marked. The probe is
  `Settings.Queries.get_setting_by_key/1`, a direct row read, so `update_mode`
  does not short-circuit it. `:confirm` defaults to a no-op when `:read` is
  injected.
- The task line says "Adding although their module is switched off", and it is
  still printed before the candidate is parsed. `add_worker_entries_to_crontab/4`
  prints it only after a write (`{:ok, result}` other than the unchanged base).
  The fresh-install heredoc still prints it while the block is being built.
- `ConfigSplice.append_to_list/5` raises `ArgumentError` for a non-map
  `comments:` and for a key that is not one of the entries being added, and
  for a value that is not one `#` line.
- `:total_timeout` (30s) bounds the module answers. A module gets its own
  timeout or the time left, whichever is less. With nothing left it is not
  asked and not marked. Names are asked afterwards, with `update_mode` already
  restored.
- The comment on `with_settings_reads/1` says the cache clear covers this
  process and not another process for an instant. `update_mode` is put back in
  `after`, including when the confirmation probe raises.

`update_mode` is lifted only for the ask, and only when it was already on. The
modules run in unlinked processes that carry `$callers`. A comment line cannot
leave the line: `comment_safe/1` folds whitespace, controls and braces, and the
splice rejects a comment that contains a newline.

## Left

The hole named with finding 1's fix still stands. A module whose `enabled?/0`
swallows a failed read and returns `false`, and whose confirmation probe then
succeeds, is marked off. Closing that means the module's own read has to stop
answering the default on a database error, which `Settings.get_boolean_setting/2`
and the modules' `rescue _ -> false` both do. The `migrate_legacy/0` case is
unchanged: a key that moves at boot can read as off during the update.

No further bug. The entry stays active either way; a wrong note is not rewritten
later.
