# Release review for 3.15.0 (Grok review)

**Scope:** unpublished `v3.14.1..HEAD` (`3.15.0`), after the Claude, Gemini and Vibe
reviews and their committed fixes. Those files were read and their fixed items were
not re-opened. This pass looked for further bugs in the same range and applied the
fixes below. They are uncommitted. Nothing has been pushed or published.

**Reviewed:** 2026-12-31

## Verdict

The release is in good shape once these fixes land. The earlier reviews covered the
large notification, storage, CSP and upload-queue work. What remained was a set of
medium bugs: short numbers that print in scientific notation, a duplicate re-upload
onto an empty local mount, a form-mode list that forgets an emptied column, a
company notice with no record that switches and then opens `/`, and a few
fail-closed / redaction gaps in the notification paths this release hardened.

A first cut of the storage check treated every unknown bucket answer as "do not
write". That blocked legitimate restores (an object HEAD that answers 403, one
unplugged bucket beside a healthy one, a folder replaced by a file). It also added
HEADs the existing tests forbid. That version was removed. The check that remains
refuses only an empty local mount.

## Findings (fixed, uncommitted)

### BUG - MEDIUM: short numbers and byte sizes printed scientific notation

- **Files:** `lib/phoenix_kit/utils/number.ex`, `lib/phoenix_kit/utils/format.ex`,
  `lib/phoenix_kit_web/components/core/number_formatter.ex`
- `"#{Float.round(999_950 / 1_000, 1)}"` is `"1.0e3"`, so `format_short(999_950)`
  was `"1.0e3K"`. A locale that rewrites the decimal mark turned that into
  `"1,0e3K"`. `Format.bytes(1_023_949)` did the same (`"1.0e3 KB"`).
- An explicit `decimals` on `:short` below 1,000 truncated (`4.7` with
  `decimals: 1` rendered `"4"`), which was worse than omitting `decimals`.
- **Fix:** print with `:erlang.float_to_binary/2`, keep one fractional digit, and
  step the suffix when the coefficient is `1000.0` (K→M, M→B; KB→MB, MB→GB).
  Billions and GB stay `1000.0B` / `1000.0 GB`. Below 1,000, `decimals` keeps
  that many places. Tests in `number_formatter_test.exs`, the `format_short`
  doctest, and `Format.bytes/1`.

### BUG - MEDIUM: a duplicate re-upload wrote onto an empty mount

- **Files:** `lib/modules/storage/services/manager.ex` (`empty_mount?/1`),
  `lib/modules/storage/storage.ex` (`verify_file_in_storage/1`)
- `file_exists?/1` reads an empty local folder as a missing object. Records that
  say the folder holds files mean the disk is not mounted. Writing then stores
  the bytes on the root filesystem, under the mount point, and reports a restore.
- **Fix:** that one case returns `{:error, :storage_unchecked}` and writes
  nothing. A deleted object, a 403 HEAD, a missing directory (`:no_folder`,
  where `mkdir_p` is the restore), and a folder replaced by a file
  (`:not_a_folder`) still follow the old write path. The missing-instance path
  (`recreate_file_instances/5`) does not ask buckets before the write.
- **Test:** `restore_missing_file_test.exs`, "an empty folder that records say
  holds files is not written into". The rest of that file was re-run after the
  check was narrowed (41 tests, 0 failures).

### BUG - MEDIUM: emptying a form-mode draggable list dropped the field

- **Files:** `lib/phoenix_kit_web/components/core/draggable_list.ex`,
  `priv/static/assets/phoenix_kit_admin.js`
- A move that emptied the source list left no input of that list's `input_name`.
  The `phx-change` omitted the field and the cast kept the old order, so the
  item was drawn in both lists. Vibe's review of PR 1171 recorded this as a
  leftover.
- **Fix:** a blank hidden input (`data-sortable-blank`, value `""`) is inserted
  before the event that serializes the form. The same blank is in the empty
  render. An emptied list posts `[""]`. A blank is not an id. Callers ignore it.
  JS tests cover a same-form empty and a move into another form.

### BUG - MEDIUM: a company notice with no record switched, then opened `/`

- **Files:** `lib/phoenix_kit_web/live/notifications_bell.ex`,
  `lib/phoenix_kit/notifications/open_link.ex` (`default_path/1`),
  `lib/phoenix_kit_web/controllers/push_open_controller.ex`
- The bell passed `record link || notification_default_link` into
  `OpenLink.path/3`. With no record link that argument was `/admin`. A notice
  that names a company the person may act for replaced it with the switcher.
  After "Switch and open", the controller used `Render.link || Routes.path("/")`.
  `/` belongs to the host and may 404. The inbox already passed only the record
  link and stayed on the page when it was nil.
- **Fix:** the bell passes only the record link. A nil path navigates to
  `OpenLink.default_path/1` (the old bell helper: `/admin`, blank stays put,
  a saved `/dashboard` stays put when that page is compiled out) and does not
  switch. The open URL is still the switcher: a direct GET/POST switches, then
  lands on that default, or on `/admin` when the default is blank.
- **Tests:** `company_notification_link_test.exs` (the whole file, 20 tests,
  0 failures), including the blank-default case.

### BUG - MEDIUM: notification failure paths still leaked or skipped the inbox

- Atom keys in `notification_type_defaults` (`security:`, `:email`) were ignored.
  A string key still wins. `String.to_existing_atom/1` only.
- `Activity.log/1` logged `Exception.message/1` and `inspect(reason)`. It now
  logs the class and `shape/1`, and a refused changeset names the action and
  the fields.
- A digest delivery job with no readable `expires_at` returned `:ok`. It is
  cancelled, same as a malformed expiry.
- A throw while choosing channels escaped `fail_closed/1`. It now answers no
  external targets, as a raise or an exit already did.
- `Types.safe_collect/1` logged the exception message. It logs the class only.
- `record_digest_recipient/2` rescued and returned `:ok`, but a checkout exit
  escaped it. `route_activity/2` calls it before the inbox insert, and
  `create_from_activity/2` then answers `{:ok, :skipped}`, so the notice was
  dropped. It now catches `:exit`, logs the word `exit`, and returns `:ok` so
  the inbox insert still runs. No separate test: the function is private and
  the exit is a dead pool, not a value the suite can raise on cue.

## Checked and left

- The three owner-decision notes in `dev_docs/todos.md` (type-registry rebuild,
  standalone delivery vs digest cadences, impersonation vs preference writes).
- VAT `Decimal.from_float` for 7.7 / 25.5 / 8.1, mentions `:people` with
  `:only`, referral unknown-IP global bucket, `unless_rolling_back`, account
  gate, `with_seconds` on a 12-hour clock, and the OpenLink loop (already
  closed).
- `:no_folder` still restores. A 403 object HEAD still rewrites. An unplugged
  bucket beside a healthy one still reports "Stored 1 of the 2 copies required".
- `charge_global` wording is shared with other limiters and was not reworded.
- Variant-enqueue logging still `inspect`s an exit reason
  (`storage.ex`, since 2026-09-16). Pre-existing, outside this pass.
- Other `"#{Float.round(...)}"` sites (request timer, module sizes, exif,
  orphan cleanup) were not changed. The shared formatters were.

## Verification

- `mix test test/integration/storage/restore_missing_file_test.exs --max-cases 1`
  — 41 tests, 0 failures (seed 392615), after the empty-mount narrowing.
- `mix test test/integration/phoenix_kit_web/company_notification_link_test.exs --max-cases 1`
  — 20 tests, 0 failures (seed 194951).
- `mix credo --strict` on the 14 Elixir files this pass touched — no issues.
- Earlier in this pass: number/format/draggable unit and doctest
  (19 doctests, 43 tests, 0 failures); `node --test test/js/sortable_grid_moves.test.cjs`
  (17 pass); notification and activity tests for the redaction and expiry
  fixes (40 tests, 0 failures).
- `mix precommit`, dialyzer, and the full `mix test` were not run. Dialyzer
  has been running out of memory in this container.

## Not done

The tree is dirty and uncommitted. Not pushed. Not published to Hex.
