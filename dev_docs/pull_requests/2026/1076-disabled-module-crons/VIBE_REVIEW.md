# PR #1076 — recheck after the merge (`29c6d63a6`, fixes `4393fedf3` and `2926e9bb0`)

Rechecked `PhoenixKit.ObanCrons`, the crontab splice in `PhoenixKit.Install.ObanConfig`,
`ConfigSplice.append_to_list/5` and the note regexes against merged main. Ran
`oban_crons_test.exs`, `oban_cron_switched_off_test.exs`, `oban_cron_insertion_test.exs`,
`oban_cron_backfill_sync_test.exs`, `oban_config_test.exs`, `oban_release_regression_test.exs`:
350 tests, 0 failures.

## Confirmed — the five post-merge fixes are in the code and behave as CLAUDE_REVIEW says

- `confirmed_off?/3` runs the settings probe (a direct row read `update_mode` does not
  touch) after every `enabled?/0` that answered `false`; a raise/exit there ends in
  `switched_off/2`'s `rescue`/`catch` and nothing is marked. `:confirm` defaults to a no-op
  only when `:read` is injected, so tests cannot silently skip the confirmation.
- The task line reads "Adding although their module is switched off: …" and is printed
  before the candidate is parsed (a dry run or a failed parse writes nothing, as the
  wording now says).
- `append_to_list/5` raises `ArgumentError` for a non-map `comments:`, for a key that is
  not one of the entries being added, and for a value that is not one `#` line.
- `:total_timeout` (30 s default) bounds all module answers together; a module gets its
  own timeout or what is left, and with nothing left it is not asked and not marked.
  `update_mode` is restored in `after` before the cache clear, whose comment now says what
  the cast covers (this process) and what it does not (another process, for an instant).
- The note shapes agree: `switched_off_comment/2` writes
  `# Worker: Name was off when this was added: … until it is enabled`, and
  `switched_off_note/1` (fed `Regex.escape(worker)` or `[^\s{}]+`) matches exactly that
  shape, so `drop_notes/1`/`drop_stale_notes/2` cannot eat a host's own comment. The
  worker name in a note is `inspect/1` output (no spaces), and `comment_safe/1` strips
  line breaks, controls and braces from the label.

## Fixed on main (this review) — a cosmetic compiler warning in the PR's own test

`oban_cron_switched_off_test.exs:98` embedded a raw U+2028 in the `MultilineNameModule`
name to prove `comment_safe/1` strips separator characters; every `mix precommit` logged
"invalid bidirectional formatting character". The byte is now the `\u2028` escape — the
same runtime string, 43 tests still pass, warning gone.

## Left — the remaining hole, recorded

A module whose `enabled?/0` swallows a failed settings read and answers `false`, while the
confirmation probe right after it succeeds, is still marked off (the entry stays active,
only the note is wrong). Closing that means making `Settings.get_boolean_setting/2` (and
the modules' `rescue _ -> false`) propagate database errors instead of answering the
default — a semantics change for every settings read in the kit, not a review-sized fix.
The `migrate_legacy/0` case (a key that moves at boot reads as off during the update) is
unchanged for the same reason. Both stay as GROK_REVIEW recorded.
