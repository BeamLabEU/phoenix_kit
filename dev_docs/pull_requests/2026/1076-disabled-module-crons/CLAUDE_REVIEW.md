# PR #1076 — Mark cron entries written for switched-off modules (option 3 of #1074)

**Author:** timujinne · **State:** merged 2026-11-30 (`29c6d63a6`) · **Reviewed:** 2026-11-30 at `94760771c` (base `02d19efc8`)

**Verdict:** no bug found; safe to merge. Finding 1 is worth fixing first, because what it gets
wrong is written into a host's `config.exs` and never corrected. Whether option 3 is the answer
to #1074 at all is the maintainers' choice and is not judged here.

Read from the diff and the surrounding code. The note regexes, `comment_safe/1` and
`ConfigSplice.append_to_list/5` were copied into scratch scripts and run; the project's suite was
not run here.

## Checked, fine

- **`update_mode` comes back.** The flag is touched only when it was truthy, the exact previous
  value is put back in `after`, and module code never runs in the calling process, so a raise,
  throw, exit or a crashing linked child cannot skip the restore.
- **A module that does not answer** is killed and its `:DOWN` awaited before the flag is restored;
  a late answer is flushed, and a cache fill in flight is dropped by the generation guard.
- **Other readers of `update_mode` in the window:** `Settings`, `Dashboard.Registry.write_call`,
  `ModuleRegistry.run_all_legacy_migrations` (boot only) and the supervisor (init only). None is
  reached by a plain `enabled?/0`; a host process that reads a setting in the window gets the
  real value, which is cleared afterwards.
- **The probe** is the query the cache's own miss-fill uses and `Setting` uses
  `PhoenixKit.SchemaPrefix`, so a named-schema install is honoured. No repo, a missing table or
  column, or a dead pool all end in "nothing marked" (`rescue` and `catch`).
- **Only an exported `enabled?/0` returning exactly `false` counts.** `oban_crons/0` is still
  called once per module; a worker with several declarers is marked only when all are off; a run
  that adds nothing reads no settings.
- **Install and update both reach it** (`add_oban_configuration` → `patch_oban_config`). No cron
  worker is added, so the three-places rule of `oban_config.ex` does not apply.
- **The splice (run).** Parseable and unchanged elsewhere for tab indentation, CRLF, a one-line
  list, a first entry on the `[` line, a list ending in comments and a trailing comma. A comment
  never lands inline.
- **Labels (run).** Line breaks (U+2028 and U+0085 included), bidi controls and braces are
  removed, 200 characters are cut to 80; invalid UTF-8 falls back to "The module".
- **Notes (run).** A note for `Foo.Worker` does not match `Foo.WorkerTwo` or `Bar.Foo.Worker`.
  `# {"…", Foo.Worker}` still declines. Stale-note removal stays inside this app's `crontab:`,
  removes whole lines only and is dropped when the append writes nothing.
- **Tests.** Every file that sets `update_mode` is `async: false`. The one `async: true` test
  runs only with a database, where the flag is unset, so the lift writes no global env there.

## Findings

1. **IMPROVEMENT - MEDIUM — a read that fails after the probe is written down as "was off".**
   `oban_crons.ex` `off?/2`, `read_settings/1`. The only proof that settings can be read is one
   probe before the first module is asked. After it, a failed read looks exactly like `false`:
   - the modules that declare crons (agent, ai, billing, bookings, ecommerce, entities) implement
     `enabled?/0` as `Settings.get_boolean_setting(key, false)` inside `rescue _ -> false`;
   - `get_boolean_setting/2` and `get_setting_cached/2` themselves answer the default on a raise
     or an exit (`settings.ex:1441`).
   So a checkout timeout or a dropped connection between the probe and a module's read marks an
   enabled module as switched off, in the comment and in the task output. The entry stays active,
   so nothing stops running, but the note is never rewritten: it tells whoever reads `config.exs`
   later something false. The PR's own sandbox test says the same ("one that cannot read answers
   `false`, and its enabled module would be marked").
   - Fix: repeat the probe after the asking, inside `with_settings_reads/1`, and answer
     `:unreadable` when it fails. Stricter: confirm each `false` with a probe right after it.
   - Same class, not verified: a module whose key is moved by `migrate_legacy/0`, which does not
     run under `update_mode`, reads `false` at update time and is on after the next boot.
   - Not reproduced; it follows from the three places that swallow the error.
2. **NITPICK — the "Added although their module is switched off" line can precede a write that
   does not happen.** `oban_config.ex` `generated_module_cron_lines/2` and the backfill print it
   while the candidate text is still being built; `patch_oban_config/2` can then fail its parse
   check and write nothing, and `--dry-run` never writes. Print it from `report_patch/2`, or word
   it "Adding …" like the line next to it.
3. **NITPICK — `ConfigSplice.append_to_list/5`, `comments:`.** A value that is not a map raises
   `BadMapError`, not the documented `ArgumentError`; a key matching no entry is ignored. The one
   caller passes a correct map.
4. **NITPICK — no total deadline.** Five seconds per module, one after another, with the flag
   lifted for the whole of it. Only owners of entries about to be added are asked, so the number
   is small in practice.
5. **NITPICK — `Cache.clear(:settings)` is a cast.** The comment's "keeps what was just read from
   being served to the rest of the run" holds for the calling process, not for others for an
   instant. Harmless here.

## Fixed on main after the merge

- **Finding 1.** Every `false` from a module's `enabled?/0` is now confirmed by reading the
  settings table once more right after it (`confirmed_off?/3`, the same probe as before the
  asking). When that read raises or exits, the whole question ends in `switched_off/2`'s
  `rescue`/`catch` and nothing is marked. A new `:confirm` option is the test seam; it defaults to
  nothing when `:read` is injected. Two unit tests: a failing confirmation marks nothing, and only
  a `false` is confirmed, once per module. A failure and recovery inside one module's read, before
  the confirmation, can still slip through; the `migrate_legacy/0` case is unchanged.
- **Finding 2.** The line now reads "Adding although their module is switched off: …", like the
  "Adding … cron entries" line next to it: it is printed before the candidate is parsed and
  written, and on a dry run. It was not moved into `report_patch/2`.
- **Finding 3.** `ConfigSplice.append_to_list/5` raises `ArgumentError` for `comments:` that is
  not a map, and for a key that is not one of the entries being added. One test.
- **Finding 4.** New `:total_timeout` (30 s by default) for all the modules' answers together.
  A module gets its own timeout or what is left, whichever is less; with nothing left it is not
  asked and not marked. One test. The modules' names are still asked afterwards, 5 s each, with
  the flag already restored.
- **Finding 5.** The comment above `with_settings_reads/1` now says what the clear guarantees
  (this process) and what it does not (another process, for an instant). No behaviour change.

`mix precommit` passes; the cron and install tests: 8 doctests, 700 tests, 0 failures.

## Other agents' fixes, re-checked 2026-12-01

Read at `4ef2bc20f` (Codex); holds.

- **The confirmation and the names now share the total deadline.** The confirmation runs in a
  process of its own like the modules do, with what is left of the time; when it fails, times out
  or has no time left, a `throw` ends the question in `switched_off/2` and nothing is marked. The
  throw passes through the `after` of `with_settings_reads/1`, so `update_mode` is restored.
  `confirmed_off?/3` from my fix is gone; its two tests still pass against the new code.
- **One name lookup per module**, not one per worker.
- The U+2028 in the test module's name is written as an escape now (`ddb038645`), which removes
  the compile warning.
- Left as it is: the comment above `switched_off_workers/3` still says `total` where the code
  now takes a deadline. Still open, as all three reviews say: a module that swallows a failed
  read, followed by a confirmation that succeeds, is marked off.

Cron tests: part of a 266-test run, 0 failures.
