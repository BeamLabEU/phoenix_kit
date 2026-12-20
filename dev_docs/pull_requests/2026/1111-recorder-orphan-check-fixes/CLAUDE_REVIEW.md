# PR #1111 — Name the recorder's finish button; fix the orphan check, duplicate-store crashes, dashboard CSS, HTTPS geolocation and hidden-page highlighting

**Author:** mdon · **State:** open, merged onto `main` (PR head `e2c733ec8`, 6 commits) · **Reviewed:** 2026-12-20

**Verdict:** sound, merged with two follow-ups. The storage fix is the careful part of the PR and
holds up when traced. One sidebar case lit two sections. An unusable geolocation provider list
turned lookups off with no warning. Both are fixed.

## Findings

### BUG - MEDIUM: a hidden page that matched only a prefix lit a second, wrong parent — fixed

`TabHelpers.activate_hidden_parents/3` skipped lighting only when a sidebar entry was exactly the
page (`Tab.same_page?/2`). Hidden tabs default to `match: :prefix`. Take a hidden
`/admin/shop/:slug` (parent Categories) next to a visible `/admin/shop/orders`, on
`/admin/shop/orders/123`:

- Orders lit itself by prefix;
- `:slug` matched `orders`, plus a trailing segment, so Categories lit too.

That was two sections, one of them wrong.

Fix: when a visible tab is already active, a hidden page lights its parent only if its match ends
where the path ends (the last element of `Tab.match_rank/2`). The PR's own case, "a visible tab lit
by a prefix does not hide the page below it", still passes because there the hidden page ends
where the path ends. New test: "a hidden page that matched only a prefix does not light a second
parent". It fails on the PR's code.

### IMPROVEMENT - MEDIUM: a provider list with no known name turned geolocation off silently — fixed

`Geolocation.providers/0` fell back to the defaults for an empty list, but not for a list whose
entries were all filtered out. `[:nope]`, or `["ipwho_is"]` read from an env var, became `[]`.
Every lookup then answered "No geolocation provider configured", and nothing was logged above
debug. Such a list now reads as the default, with a warning. The test covers strings.

### IMPROVEMENT - MEDIUM: no connect timeout on provider requests — fixed

`make_http_request/1` set only `receive_timeout: 5_000`. Req's connect timeout defaults to 30 s
(`deps/req/lib/req/finch.ex`). With two providers tried one after another during a sign-up, a
provider that drops packets held the request far past the ~10 s that `qr_login.ex` assumes. It is
now `connect_options: [timeout: 3_000]`.

### IMPROVEMENT - MEDIUM: the duplicate-store recovery is tested only through the helper — not fixed

`concurrent_duplicate_store_test.exs` calls `Storage.on_dedup_conflict/3` with a forged
`Ecto.ConstraintError`. Nothing drives the new wiring:

- `store_checked_file`;
- `Auth.update_user_avatar/4`'s `{:ok, file, :duplicate}` clause, including restoring a trashed
  duplicate and the `:file_not_found` answer when the winner was deleted meanwhile;
- the `UploadController` clause.

The helper is the part that decides, and it is well covered. An avatar test that stores the same
bytes twice, once with the first copy trashed, would close the gap.

### NITPICK: the loser of a duplicate store may wait up to 30 s

`await_dedup_winner/3` polls every 200 ms until the winner's row has an `original` instance, which
is up to 150 queries in the request that lost the race. It is bounded and only runs in that race,
so it is acceptable. Recorded so the bound is not raised casually.

### NITPICK: `POST /api/upload` crashed only in the race

`process_upload` already looks up the uploader's row with the same checksum before storing, so the
new `:duplicate` clause there fires only in the race, not on every repeat upload as the PR text
suggests. The fix is still right.

A pre-existing gap, not this PR's: that early lookup returns a **trashed** duplicate's uuid without
restoring it, unlike the avatar path and `place_stored`. A file attached through the API can then
be purged from the trash. Worth a follow-up.

### NITPICK: smaller sidebar points — not changed

- `hidden_admin_tabs/1` reads the registry a second time on every sidebar render, even when no
  hidden tab has a parent.
- A hidden page whose parent is itself hidden lights nothing; following the parent chain to the
  first visible ancestor would fix that.

Both are cosmetic.

### NITPICK: a shipped guide cites `dev_docs/`

`guides/custom-admin-pages.md` goes to HexDocs and points at a `dev_docs/` path, which is never
published. Other shipped guides already do this.

## Checked and holds

- **Duplicate store.**
  - The dedup index has no `unique_constraint` in the changeset, so the losing insert really raises
    `Ecto.ConstraintError`.
  - The constraint name is matched by its suffix, so a table prefix does not break it.
  - Inside a caller's transaction the error is re-raised, because the transaction is already
    aborted.
  - The row is answered only once it has an `original`. A winner deleted meanwhile is retried
    once.
  - No stored object is written or deleted, so the content-addressed keys are untouched.
  - The trashed avatar is restored through `restore_file_into/2`, which runs
    `Libraries.check_managed`.
- **Orphan check.**
  - Table names come from `ModuleRegistry.all_file_references/0` and the built-in list, not a
    hard-coded list.
  - The query is parameterised (`unnest($1::text[])`, `to_regclass(quote_ident(n))`) and limited
    to tables, views and foreign tables.
  - An unusable name fails closed, so a file is kept, never newly flagged.
  - Named-prefix installs now see the built-in tables too.
- **Stylesheet.** The dashboard layout now uses the host's `/assets/css/app.css` the way
  `layout_wrapper.ex` does. The kit's own assets still go through `Routes.path`.
- **Hidden-page highlighting.**
  - Paths are canonicalised (query, URL prefix, locale, `canonical_admin_path`).
  - A parent the viewer cannot see stays dark.
  - A lit subtab opens its ancestors.
- **Recorder.** The finish label is escaped by HEEx, and no JavaScript reads the button text.
- **Geolocation.**
  - Both default providers use HTTPS; plain-HTTP `:ip_api` is used only when a site names it.
  - The lookup still runs only while the setting is on (off by default).
  - The changed string is in the `.pot` and every `.po`.

## Run

- Follow-up: ebc293d16 ("Fix a hidden page lighting a second sidebar parent, and geolocation
  turned off by an unknown provider list").
- Gate on the tree with #1109, #1110, #1111 and every follow-up: see "Gate" below.

## Gate (all three PRs and their follow-ups, 2026-12-20)

- `mix precommit` passes:
  - compile with warnings as errors, `deps.unlock --check-unused` and `test.compile`;
  - format, `credo --strict` and dialyzer;
  - `mix test.js`: 1639 tests, 0 failures.
- `mix test` on a scratch database that built the whole chain: 102 doctests, 19595 tests,
  1 failure, 34 skipped, 1 excluded (`:requires_createrole`).
  - The failure is `constraint_declaration_test.exs:100`, a 60 s timeout inside
    `Code.ensure_loaded?/1` over every module. `mix precommit` (compiling, dialyzer) was running at
    the same time.
  - The file passes alone in 2.2 s.
  - This is the code-server starvation known from `phoenix_kit_doctor_orphaned_fk_test.exs`, not a
    regression.
