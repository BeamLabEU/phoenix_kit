# Release review for 3.13.0 (Claude review)

**Range:** `v3.12.0..e08aad54b` (3.12.0 was published 2026-12-12) · **Reviewed:** 2026-12-20,
after the [Codex](CODEX_REVIEW.md) and [Gemini](GEMINI_REVIEW.md) reviews and their fixes.

## What the range holds

| Area | Commits | Reviewed before |
|---|---|---|
| PhoenixKit Console agent, live view, reports, V240; `PhoenixKit.Console` renamed to `PhoenixKit.CLI` | `179c12def`..`48487b09b` (PR #1108), `db4b0ac4a` | [#1108](../../pull_requests/2026/1108-console-agent/CLAUDE_REVIEW.md) |
| Console: holds, stale actions, translations | `051e24cf4` (Codex) | no |
| Console: address check, confirmation rollback, forget order, report isolation | `0c91a89d5` (Gemini) | no |
| Modules page in two tabs, disabled-module redirect | `6225486fd` | no |
| Settings → API: MCP switch, Private API wording, Access section | `f72f91306`, `03a524574` | no |
| Permissions matrix: pinned header and section labels | `71db920f6`, `d6444e175` | no |
| Relationships between organizations (`AccountLinks`, V241) | `590ef7c4a` | no |
| Sign-in on Ueberauth 0.12 | `5197f345e` | written in this session |
| Dependency updates (lock only) | `4c301c894`, `d9f1436d3` | no |
| HexDocs references | `d1605ad4d` (Codex) | no |

How it was reviewed: the Console fixes of Codex and Gemini by hand, each traced through the
code and then probed with tests of cases their own tests do not cover. The organization
links commit, and the API switch, Modules page and permissions matrix commits, went to two
separate reviewers (subagents) that had not seen the code before; every finding they
returned was checked against the code, and reproduced with a failing test, before it was
fixed or written down here.

## Verdict

Ready for release with the fixes below. One of them changes released behaviour and is
worth the release note it got: the switches on Settings → API flipped the stored value, so
a click on a page that was behind did the reverse of what it was made for.

## Findings

### BUG - MEDIUM — A switch on Settings → API flipped instead of setting (fixed)

`lib/phoenix_kit_web/live/settings/api.ex`, `api.html.heex`

`toggle_switch` wrote `not switch_on?(name)`, and the page has no subscription that would
bring it up to date. Two admins (or two tabs) show MCP on; the first switches it off; the
second, still showing "on", is clicked to switch it off. The server read `false`, wrote
`true` and said "The MCP setting was saved". The same for the private API, the public API
and the password switch, the first two of which are released. For a switch whose "off"
means "nothing answers at this address", the wrong direction is the one that matters.

Each switch now sends the state its page does not show (`phx-value-state`), as the module
switches of the same page already did, and the handler writes that state. An event with no
state, or another one, is refused. Tests: two pages on one setting, in both directions; a
forged event without a state; the existing lost-`api` and Owner-only tests now send a state,
so they still reach the check they are about.

Not changed: a refused write (rights lost mid-session) leaves the browser's checkbox as
clicked while the page's value did not move. The OAuth panel solves that with a nonce in
the row's id; the four switches here do not, as before.

### BUG - MEDIUM — The organization search took the page down for a NUL (fixed)

`lib/phoenix_kit/users/person_organizations.ex`, the two components that search with it

`PersonOrganizations.search/2` passed the term to `ilike`. A NUL is valid UTF-8 and
PostgreSQL refuses it in a text parameter, so a `search` or `submit` event with one raised
`Postgrex.Error` and the LiveView crashed. A term that is not text had no clause. Only an
Owner or Admin reaches the events, so it is a crash a person does to their own page, but
the People row has had it since 3.5.0 and the new Relationships row took it over.

The search drops NUL characters; both components take the events only for a text term, and
`PersonOrganizations`, which had no catch-all clause, has one now.

### IMPROVEMENT - MEDIUM — "My API keys" named the MCP address while MCP was off (fixed)

`lib/phoenix_kit_web/live/components/personal_api_keys.ex`

The new switch is asked by every server path (checked: both MCP forwards, `BodyGuard`,
every OAuth door, the public guide, `/llms.txt`), but this page showed
`<base>/mcp/admin` whatever its value. The holder of a personal key cannot open
Settings → API, so an address that answers 404 had no explanation anywhere they can look.
The line is rendered only while `Config.mcp_enabled?/0`.

### IMPROVEMENT - MEDIUM — The links of an organization were read at every render of its page (fixed)

`lib/phoenix_kit_web/live/components/organization_links.ex`

`update/2` read every link of the organization, with both accounts and both authors, and
the link types. The page passes `can_edit={can_edit_organizations?(assigns)}`, which
defeats change tracking, so `update/2` ran on every change of the page: a flash, a note
being typed. The read now happens on the first render, for another organization, and when
the page says the links changed (`rev`, which it already passed for that purpose).
Not changed: the Relationships tab still lists every link without pages. Fine for tens;
an organization with thousands of links needs pagination there.

### NITPICK — `AccountLinks.count_of/1` and `any?/1` raised for a value that is no uuid (fixed)

Unlike `linked/2` and `linked?/3` they interpolated the argument as given. Core passes
loaded uuids; these are host functions, so they now answer `0` and `false`.

### NITPICK — The disabled-module redirect named a sub-permission (fixed)

`lib/phoenix_kit_web/users/auth.ex`, `deny_module_disabled/2`

A view gated by a dotted key of a disabled module redirected to
`?show=disabled&module=x.sub`; the card is `x`, so nothing was marked or focused. The
redirect now names the parent key. No shipped core view is affected (core's dotted keys
belong to sections that cannot be disabled); a module's view is.

### NITPICK — One assertion of the organization links tests could not fail (fixed)

"it opens nothing" compared two scopes both read after the link was made. It now compares
roles and permissions read before the link with those read after, for the acting session
and for the other organization.

### NITPICK — Lock order when the acting admin is deleted mid-click (not fixed)

`AccountLinks.end_link/2` and `delete/2` lock the link row, then the admin's user row;
deleting that admin locks the user row, then the link through `SET NULL`. One side gets
PostgreSQL's deadlock abort, only when an admin is hard-deleted during their own click on
a link they made or ended. Traced, not reproduced. `add/5` takes the locks in the safe
order.

### NITPICK — Every refused insert of a link reads as `:already_linked` (not fixed)

`AccountLinks`, the insert in the shared body: any changeset error is reported as the
unique index. The only one that can happen after the checks above it is the index, so the
answer is right today; a validation added to `AccountLink.changeset/2` later would be
reported as a duplicate.

## The Codex and Gemini fixes, rechecked

Each claim was read against the code before and after, and the new code was probed.

| Fix | Holds | How it was checked |
|---|---|---|
| A hold (`forked`, `quarantined`) survives a failed check-in, a pause and a resume (`Link.local_status/2`, `Live.available/1`) | yes | Read every writer of `last_reply_status`; the only ones that clear a hold are an acknowledged check-in and `revoked`. New test: a hold answered to the very first check-in survives the next Confirm, which sends a bare heartbeat. |
| State changes compare the stored status and reply status (`ConsoleAgent.transition/2`) | yes | The risk in a conditional write is the caller that is behind for good. `CheckIn.record_failure/2` now uses it, and a failure that is never recorded leaves `next_due_at` in the past, which would make the job run again at once, for ever. It cannot happen: `CheckIn.run/2` re-reads the row in `commit_next/1` and records against that. New test: three failed jobs in a row, each moves the due time on and counts. |
| Confirm after a failed first check-in | yes | The reply status is `error` by then, so the struct of the first click no longer matches. The page passes the link as it is now (`with_link/2`), not as shown. New test: the old struct answers `:gone`, the fresh one activates, and the retry presents the same token pair as the failed attempt. |
| The rollback of a failed confirmation spares a link that already succeeded | yes | Read; Gemini's test covers it. |
| `normalize_console_url/1` on `URI.new/1` | yes | Called the function with 34 addresses its tests do not have: user info, port 0 and 99999, a backslash, a space, a NUL, a line break in the path, `javascript:`, `ftp:`, `mailto:`, a fragment with `@`, an empty host, plain `http` to a public host. Each is refused or reduced to its origin, as intended. An internationalised host in Unicode is refused now (`URI.parse/1` let it through before); its `xn--` form works. `https://good.com.` (trailing dot) is kept as written, so it is a second address for the same console; harmless, the console sees two sites. |
| `forget/2` deletes the row before telling the console | yes | The notice is signed from the struct in memory and needs no row; a second forget finds nothing to delete and sends nothing. |
| `Items.answer/4` under `Task.Supervisor.async_nolink/2` | yes | Read; Gemini's test kills a linked child. |
| The 738 Console translations | yes | All nine catalogues: 5,679 entries each, none empty, none fuzzy, no placeholder that differs from its msgid. Read a sample in Estonian and Russian. |
| `PhoenixKit.Console` delegates | yes | Its seven functions are the seven public functions of `PhoenixKit.CLI`. |

Still open from the #1108 review, by choice: the console's address is not checked against
internal addresses. A console on a company's own network is a legitimate target, the
address is typed by a holder of `settings.security`, and only `https` is accepted outside
localhost.

## Checked and found in order

- **Organization links.** Every write rebuilds its authority inside the transaction
  (`Actor.admin/1`); a forged person, an acting type and a choice the form does not offer
  are refused; both ends are locked in uuid order with the partial unique index behind
  the check; a mutual mirror is refused through `stored_order/3`; no scope, session or
  permission code reads the table. V241 is prefix-safe and re-runnable, its table is in
  the core list of `ModuleOwnedTables`.
- **MCP switch.** A missing row is on, an unreadable store is off, a dead cache falls
  through to the database. The event runs behind `with_access/2`; the key is not in
  `Settings.form_setting_keys/0`. REST is not affected by it.
- **Modules page.** The redirect's key comes from the server and is encoded; the tab,
  filter and module parameters are matched against fixed values; the cross-session
  message carries a module key only.
- **Permissions matrix.** Classes only: no inline style, script or handler, no hook.
- **Dependencies.** 23 lock changes, no major version; the four Ueberauth packages are the
  ones the sign-in code was adapted to in `5197f345e`.
- **Changelog.** One `## 3.13.0` heading over everything since 3.12.0; no entry sits
  under a published version.

## Verification

The fixes are in `881a52128`.

| Check | Result |
|---|---|
| Full suite on `e08aad54b`, before any change of this review (scratch database, `--max-cases 8`) | 102 doctests, 19,458 tests, 0 failures, 34 skipped, 1 excluded (`:requires_createrole`) |
| The nine new tests against the code without the fixes | the six for the fixes fail, each for its finding (`Postgrex.Error` 22021 for the NUL, `Ecto.Query.CastError` for the uuid, the switch back on, the MCP address shown); the three Console tests pass, as they test fixes already made |
| Full suite on `881a52128` | 102 doctests, 19,467 tests, 0 failures, 34 skipped, 1 excluded |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,568 JS tests) | passed |
| The nine translated catalogues | 5,679 entries each, 0 empty, 0 fuzzy, 0 placeholder mismatches |

Not run: `mix prerelease` (the publishing gate; it belongs to the release), and no browser
was opened, so the pinned header of the permissions matrix and the Modules tabs were read,
not looked at.

## Follow-up on 2026-12-20: the Codex offline findings

Codex's [follow-up](CODEX_REVIEW.md) (at `d3fdc9dd7`, committed as `b2bce3cbc`) held the
release on seven bugs in Media offline and one documentation item. Each was reproduced
before it was fixed: every new test below was run against the code without the fix and
failed there, for the reason the finding gives. All eight are fixed in `7b31f3448`.

### BUG - HIGH — Offline copies and pending edits follow the wrong account (fixed)

Confirmed on all three paths. The worker answered Etcher's browser-wide `etcher-offline-v1`
copy of a page to whoever was signed in; a worker registered on the page it was keeping had
never seen a navigation, so it knew no one and the first reload with no connection failed;
and the page's sync sent every `file:<uuid>` drawing on the device, whoever drew it.

- **Worker** (`phoenix_kit_offline_sw.js`): `fromEtcher/2` answers a page copy only when the
  copy's own `x-pk-user` names the person signed in. A copy that names nobody is answered
  only for a file (a script, a tile), never for a page. On `etcher-offline:keep`, a worker
  that has learned no one yet (`learned`) reads the page from the network first, which
  carries the header.
- **Drawings**: the offline key is now `file:<file uuid>@<person uuid>`
  (`MediaCanvasViewer.offline_key/2`, `offline_key_for/2`, and the manifest's drawings). The
  page reads, counts and sends only keys of the person it was rendered for
  (`PhoenixKitOffline.person()`); with no person it sends nothing.
- **Thumbnails**: the burned thumbnails cache is `pk-offline-burns:<person>`.

Decision: a 3.12 key (`file:<uuid>`) names no author, so it is never sent. It stays on the
device, counted by the logout question, and goes with the logout. The alternative, sending
it as whoever opens the page next, is the bug. Consequence: an Etcher page copy made before
3.13.0, or a host page without `stamp_identity/1`, no longer opens offline (the guide says so).

Tests: `offline_worker.test.cjs` (a copy only for its account, across a switch; a page copy
with no header refused and a file served; first registration; no second read once known),
`offline_page.test.cjs` (other account's and legacy keys neither sent nor counted; no person
sends nothing; per-person thumbnails), `media_canvas_viewer_offline_test.exs`.

### BUG - HIGH — Two successful saves lose a drawing (fixed)

Confirmed: two `save_shapes/3` calls from the same empty read both answered `:ok` and the
first rectangle was gone, because `sync_annotations/3` deletes every row missing from the
list it is given. `OfflineFolders.shapes/2` now answers a `revision` (a hash of the rows:
geometry, style, metadata, title, `updated_at`, comment count, comment thread), and
`save_shapes/4` writes only if the drawing is still at that revision, checked and written
under `pg_advisory_xact_lock("pk_offline_shapes:<file>")` in one transaction. A stale,
missing or forged revision is `{:error, :conflict}` and the route answers `409`. The page
reads, merges three ways and tries again, three times, then keeps the changes on the device.

Tests (PostgreSQL): two devices, the second refused then merged with both shapes kept; an
edit and a delete meanwhile; a new comment thread meanwhile (unit on `revision/1`); no and
forged revisions; the route's `409`; the page's retry with the new revision and its stop
after three. Disabling the comparison fails four of them.

Not covered: the online viewer's save (`sync_annotations/3` from the LiveView) takes no
lock and sends its whole list as before, so an online save that lands inside an offline
write's transaction is still last-write-wins. An online save between the offline read and
write moves the revision and is caught.

### BUG - HIGH — An interrupted refresh labels old bytes as the new version (fixed)

Confirmed in the worker harness. The downloader now asks with `x-pk-download: 1`; for such
a request the worker never falls back to a copy of another version (it goes to the network,
and a network failure is a failure), and the downloader refuses an answer whose `x-pk-v`
names another version (counted as failed, retried next run). The older copy still answers
a display request when the network fails.

Tests: `offline_worker.test.cjs` (a download never gets older bytes), `offline_packs.test.cjs`
(the header is sent; an older worker's stale answer is not stored as the new version and is
fetched again by the next run).

### BUG - HIGH — Media reports success without a usable offline page (fixed)

Confirmed. `MediaOffline.views` now counts a viewer or folder page that did not come back,
or came back without the browser in it, and stops the download as "not ready" with
nothing stored. `PhoenixKitOffline.packs.download` takes `opts.confirm`, asked only after a
run with no failed file: the pack is `complete` only if it resolves `true`, otherwise
`reason: "not_ready"` and the pack stays incomplete (a refresh of a complete one too). Media
passes `keepPage`, true only when the worker kept the page and every asset with none failed;
no worker is "not ready". New message "“%{name}” is not ready offline yet. Try again to
finish.", and "some failed" no longer says the folder is offline; both in the nine catalogues.

Tests: `media_offline_dialog.test.cjs` (a missing picture or page reported; the download
complete only for a full keep, not for a partial one, a refusal, no answer or no worker),
`offline_packs.test.cjs` (confirm asked only after a clean run; a refusal leaves it
incomplete).

### BUG - MEDIUM — Offline Media ignores a library's listing rule (fixed)

Confirmed in PostgreSQL. `may_open_library?/2` for a non-user library now also asks
`Libraries.listed_for?/2`, so summary, manifest, shapes and save all follow what Media
lists. Test: a hidden library with each of `:none`, `:admins`, `:uploaders` and `:own_only`,
for an Admin and a plain Media holder, on all four paths; removing the check fails it.

### BUG - MEDIUM — An uncached navigation fails after six seconds (fixed)

Confirmed. `navigation()` still serves a kept copy after six seconds, but only if one exists;
otherwise it waits for the network. Tests: a 6.2 s uncached page arrives; a slow kept page is
served from the copy.

### BUG - MEDIUM — A downloaded folder has only one browsable page (fixed)

Confirmed. `views()` now fetches every page of each folder (the last page read from the
first page's pagination, capped at 200) at the page size on screen (under Auto the measured
size, which the page-size select now exposes as `data-per-page`), and the offline page keeps
them per folder and page. Offline, the pagination bar opens kept pages in place (and in the
address bar and history), and Next/Previous run through the folder's kept pages in order.
Tests: `offline_page.test.cjs` (page two opens offline; Next from the last picture of page
one opens the first of page two), `media_offline_dialog.test.cjs` (every page, at the size
on screen).

### IMPROVEMENT - MEDIUM — Host guidance (fixed)

- `usage-rules.md`: `assign_role/4` with `actor:` and an example, the third argument
  explained; `user_uuid` and `references(:phoenix_kit_users, column: :uuid, type: :uuid, …)`.
- `CHANGELOG.md` 3.13.0: Media folders offline, the logout wipe, `sign_in_methods/0`, the
  recorder button names, Etcher 0.33.0, HTTPS geolocation, and the #1111 fixes (orphan
  check, hidden page parent, dashboard stylesheet), which were also missing.
- The offline guide no longer says nothing uses it, and describes the account binding of
  Etcher copies, the waiting rule, `x-pk-download`, `confirm`, `person()`, per-person keys
  and caches, folder pages and the revision.

### Verification of the follow-up

| Check | Result |
|---|---|
| Full suite with the fixes (scratch database, `--max-cases 8`) | 102 doctests, 19,601 tests, 0 failures, 34 skipped, 1 excluded (`:requires_createrole`) |
| The new tests against the code without the fixes | worker 5, downloader 4, offline page 8, Media dialog 4 fail; in PostgreSQL, disabling the revision check fails 4 and removing the listing check fails the listing test |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,662 JS tests) | passed |
| The nine translated catalogues | 0 empty, 0 fuzzy, 0 placeholder mismatches; the two new messages translated in each |
| Size of `phoenix_kit.js` | 546,366 bytes; the budget in `admin_split.test.cjs` raised from 532 to 536 KiB |

Not run: `mix prerelease`, and no real browser: the worker, downloader and page were run
in the repository's simulated browser and worker.

## Second follow-up on 2026-12-20: Codex's browser verification

Codex checked `7b31f3448` in Chromium ([its section](CODEX_REVIEW.md), `7ab80c0a6`) and
found four cases the fixes missed, plus the online/offline race this review had left open
and the changelog's unqualified claims. Each was traced in the code and reproduced in the
worker, downloader or page harness, or in PostgreSQL, before it was fixed; every new test
fails on `7b31f3448`. All are fixed in `4b3ca8124`.

### BUG - HIGH — The account check stopped at the kit prefix (fixed)

Confirmed: the worker's scope is `/`, but core's part answered navigations under the kit
prefix only, so Etcher's listener answered its copy of a host page to anyone, stamped with
another account or not at all. Core's part now answers every navigation of the site's
origin with the same rule (the network, then a kept copy only for its own account); online
that is the network, unchanged. A navigation to another origin is left alone. The first-keep
learning reads a host page too. Tests: a host page goes to the network once; Etcher's copy of
a host page, stamped and not, across a switch of account (refused to B, A's own back to A).

### BUG - HIGH — A version redirect stored the wrong image (fixed)

Confirmed in the code: `FileController` redirects a stale `v` to the current one, the
browser follows, and the downloader stored the current bytes under the manifest's version.
A download now carries `pk_download=1` in its URL (no longer the `x-pk-download` header of
`7b31f3448`, which a redirect to a bucket of another origin would have had to pass through a
CORS preflight), and the file route answers it `409` for a version that is no longer current,
never a redirect. The downloader also refuses an answer redirected to another `v` of the
site's file route, and a `409` is final for the run: the pack stays incomplete and the next
download reads a new manifest. A redirect to a bucket object of the requested version is
still stored. Tests: the route (`409`, no `Location`, `no-store`; the current version still
`200`; a private file's window URL too), the downloader (URL marker and no header, a redirect
to another version not stored and not retried, a bucket redirect stored, a `409`).

### BUG - HIGH — Assets on a separate origin left a ready folder unusable (fixed)

Confirmed: `pageFiles()` and `keepShell()` dropped other origins before counting. The worker
now keeps files of any origin: same-origin ones with cookies as before, another origin's with
CORS (a checked answer), or, from an origin that sends no CORS headers, as the page's own
`<script>` gets it (opaque, which cannot be checked; the page loaded the same address a moment
before). `keepPage(extra)` counts the page's same-origin files, `extra` (the admin bundle and
the viewer libraries, wherever they live) and the page's files of an `extra` origin (the
public bundle on the same CDN); any other origin's file is sent as `optional`, kept when it
comes and never counted, so an extension blocking a host's analytics cannot make every folder
"not ready". Offline, those files are answered from the shell on a cold start too (another
origin's scripts and styles only; its pictures and the rest stay untouched). Tests: kept,
counted and answered on a cold start; a CDN library that fails is a failure and an optional
one is not counted; the opaque fallback; the split of `keepPage`.

Judgement call: accepting an opaque answer. Refusing it would make offline Media unusable
for a host whose asset CDN sends no CORS headers; the cost is that an error page served by
that CDN at that moment would be kept. The changelog says the origin should send CORS headers.

### BUG - MEDIUM — The last page was silently capped at 200 (fixed)

Confirmed. A folder whose listing offers more than `maxPages` (200) is now refused whole with
its own message ("“%{name}” has too many pages to keep offline: %{count}; the limit is
%{max}.", in the nine catalogues), and no page past the first is fetched. Tests: 201 pages
refused, 200 kept whole.

### BUG - MEDIUM — An online save inside the offline write (fixed)

Confirmed by reading: `save_shapes/4` checked the revision against one read and
`MediaCanvasViewer.save_shapes/3` read the drawing again to diff against, so a viewer's save
committed between the two (it takes no lock) was deleted. The offline write now diffs
against the very rows the revision was computed from (`save_shapes/4` of the viewer takes
them): a shape added after that read is not in the baseline and is never deleted. A shape both
writers change keeps the last save, which is the rule between two viewers. Not done: making
the viewer's save take the lock. Its writes go through `EtcherAdapter` with their own side
effects, and wrapping them in a transaction this close to the release was not worth the risk
when the baseline already removes the loss. Test: the offline read, then a viewer's save adds
a shape, then the offline list is written: the viewer's shape stays and the offline edit is
applied. It deletes the shape on `7b31f3448`.

### IMPROVEMENT - MEDIUM — Changelog claims (fixed)

"Never overwritten" and the unqualified ready and isolation claims are replaced by what
holds: the last save wins on a shape changed both ways, folders over 200 pages are refused,
the asset origin should send CORS headers, a host page Etcher keeps needs
`stamp_identity/1`. A new entry warns hosts upgrading from 3.12: unsent 3.12 offline drawings
are never sent and go with the next logout, so devices should sync first. The guide follows.

### Verification of the second follow-up

| Check | Result |
|---|---|
| Full suite with the fixes (scratch database, `--max-cases 8`) | 102 doctests, 19,603 tests, 1 failure, 34 skipped, 1 excluded. The failure is `ListPaginationTest` "a page past the end shows the last page" (`/admin/users/sessions`), which this change does not touch; it passed three runs out of three alone, and reads every session of the table, which concurrent tests add to |
| The new tests against `7b31f3448` | worker 7, downloader 2, `keepPage` 2, Media dialog 1 fail; in PostgreSQL the `409` route test and the interleaving test fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,672 JS tests) | passed |
| The nine translated catalogues | the new message translated in each, placeholders kept |
| Size of `phoenix_kit.js` | 548,710 bytes, inside the 536 KiB budget |

Not run: `mix prerelease`, and no real browser; Codex's Chromium cases were rebuilt in the
worker, downloader and page harnesses.

## Third follow-up on 2026-12-20: Codex's second browser verification

Codex checked `4b3ca8124` ([its section](CODEX_REVIEW.md), `838458610`): the four cases of
the last round pass, and three more fail. Each was traced in the code and rebuilt in the
worker, downloader or page harness, or in PostgreSQL; every new test fails on `54a6d052b`.
All are fixed in `d644acf89`.

### BUG - HIGH — A late response restored the previous account (fixed)

Confirmed: `noteUser` took the person from whichever answer came last, and `setUser` wrote
`pk-sw-state` in completion order, so a slow page A asked for in one tab, answered after B
(or a sign-out) in another, made A the person again, in memory and on disk. Every request
whose answer may name the person (a navigation, the page fetch of a shell keep, the
first-keep read) is now stamped when it starts (`asked()`, strictly increasing), and an
answer changes the person only if its request started after the one the current person came
from. The stamp is kept in `pk-sw-state` with the person, and the state is written in turn,
always the latest, so two writes cannot land the older one last. Tests: A's late answer after
B, and after `anon`, in memory and in a restarted worker reading `pk-sw-state`, with A's kit
and host pages refused offline; a late answer naming the same person still counts.

### BUG - HIGH — An edit placeholder counted as a downloaded photo (fixed)

Confirmed: `show/2` answered the gray placeholder (200) while an edit rendered or after it
failed, before any version check, and a stand-in (another size, or the placeholder) for a
size not made yet; the downloader stored any 200 under the manifest's version and skipped it
from then on. A download (`pk_download=1`) is now answered `409` in all three cases, and an
ordinary request still gets the placeholder. The downloader also refuses any answer carrying
`x-variant-status` (the route marks every stand-in with it), for an older server or a
redirect. Tests: the route (edit rendering and failed, both sizes; a size not made yet,
versioned and not; the size itself still `200`), the downloader (each of `editing`,
`edit-failed`, `pending` not stored, and the next run fetches the photo at the same version).

### BUG - HIGH — The public bundle was optional on its own origin (fixed), and opaque copies

Confirmed: `shellUrls` counted only the page's origin and the origins of `extra`, so
`phoenix_kit.js` on an origin of its own was optional. The bundle now records the script it
ran from (`PhoenixKitInternals.kitScript`, captured while it evaluates: `phoenix_kit.js`, or
the host bundle that imports it), and `keepPage` counts it, and the page's files of its
origin, wherever it lives. A host's analytics stay optional. Test: the kit script on its own
origin is counted, an unrelated origin is not.

The limitation Codex confirmed is closed too: a required script kept from an origin with no
CORS headers (opaque, possibly a 404) is reported `unverified` by the worker, and Media says
the folder is not ready and why ("this site's scripts come from another address that does not
let them be checked (CORS headers)", in the nine catalogues). This reverses the judgement
call of the last round: such a host now has to send CORS headers for offline Media to be
ready. Tests: the worker's reply, and Media's message.

### Verification of the third follow-up

| Check | Result |
|---|---|
| Full suite with the fixes (scratch database, `--max-cases 8`) | 102 doctests, 19,606 tests, 0 failures, 34 skipped, 1 excluded (`:requires_createrole`) |
| The new tests against `54a6d052b` | worker 3 (both late-answer cases, the opaque reply), downloader 3, `keepPage` 1, Media dialog 1 fail; in PostgreSQL both stand-in route tests fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,679 JS tests) | passed |
| The nine translated catalogues | the new message translated in each, placeholders kept |
| Size of `phoenix_kit.js` | 549,332 bytes; the budget in `admin_split.test.cjs` raised from 536 to 540 KiB |

Not run: `mix prerelease`, and no real browser.

## Fourth follow-up on 2026-12-20: Codex's third browser verification

Codex checked `d644acf89` ([its section](CODEX_REVIEW.md), `30600c5e8`): the three cases of
the last round pass, and two more fail. Both were traced in the code and rebuilt in the
worker and page harnesses; every new test fails on `d405d0b97`. Both are fixed in
`820f91ed9`.

### BUG - HIGH — A failed download broke another folder that was ready (fixed)

Confirmed: `keepShell` wrote each file into `pk-shell:<person>` as it came and counted the
failures afterwards, so folder B's keep, given a 404 without CORS for the admin bundle,
wrote that opaque answer over the copy folder A's keep had verified, and A, still
`complete`, opened offline without its controls. A keep is now all or nothing: the page
and every file are fetched first, and the shell is written only when the page and every
required file came, each checked. A failed keep writes nothing, so it leaves the previous
working set (page and scripts) as it was. An optional file is written with a successful
keep, and one that cannot be checked only where nothing is kept under its address yet.
The worker's reply now counts `kept` as what was written (0 for a failed keep). Tests: A
kept, then B's keep with an opaque 404 and C's with the CDN down, then a cold worker offline
answers A's admin bundle and A's page; an unchecked optional file never replaces a checked
one.

### BUG - HIGH — Scripts a module loaded were missing from folders marked ready (fixed)

Confirmed in all three of Codex's setups: `currentScript` is null while a module runs, so
`kitScript` was empty when `phoenix_kit.js` came from a `<script type="module">` or an
`import`; a native import has no tag, so `pageFiles()` never saw it; and
`phoenix_kit_modules.js` (the install facts) on an origin of its own was optional.
`keepPage` now:

- finds the kit's script from the stack of an error made while the bundle evaluates when
  there is no `currentScript` (the lib base resolution, which also reads `currentScript`,
  is left as it was);
- adds what the page loaded with no tag, read from Resource Timing (scripts and styles by
  extension; `fetch`, XHR and beacons are not the page's files), under the same rule as
  tags: required on the page's origin, optional elsewhere;
- requires the kit's own files by name on any origin (`phoenix_kit.js`,
  `phoenix_kit_modules.js`, `phoenix_kit_admin.js`, digested or not);
- requires any tag the host marks `data-pk-offline-required` (Codex's suggestion that the
  host can say so; a host script of another origin the page cannot start without).

Tests: `kitScript` when the bundle runs as a module, from the stack (the page harness gains
a `module: true` load), and as a tag; a module's imports kept and counted on the page's
origin, another origin's optional, a fetch and a picture left out; the kit's files by name
on other origins and a marked tag required, an unrelated origin optional.

Not covered: a host module graph that imports a file the page never loaded before the
download (a lazy import not yet made) is not known to Resource Timing. The kit's own lazy
files are in `extra`.

### Verification of the fourth follow-up

| Check | Result |
|---|---|
| The new tests against `d405d0b97` | worker 4 (the two changed counts, the failed keep, the optional file), `keepPage` 3 fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,684 JS tests) | passed |
| Size of `phoenix_kit.js` | 550,778 bytes, inside the 540 KiB budget (2,182 bytes left) |

No Elixir code changed in this round, so the Elixir suite was not run again (its last run,
on `d644acf89`: 19,606 tests, 0 failures). Not run: `mix prerelease`, and no real browser.

## Fifth follow-up on 2026-12-20: Codex's fixes in `cbac041e3`

Codex reviewed `820f91ed9` (its section, `adc0a210e`), found three problems, and fixed them
itself in `cbac041e3` (`221e4b482` records its browser checks). I re-read the change and
re-ran its tests. All three fixes hold. One of them refuses some unchanged pages, which I
fixed, and I put back one behaviour the rewrite dropped, in `8461c6789`.

### What I checked in `cbac041e3`

| Codex's claim | Checked | Result |
|---|---|---|
| A failed write (body cut, `Vary: *`, pointer write) leaves the previous copy active | Read `publish/2`: the shell alternates between `pk-shell:<person>` and `pk-shell:<person>:1`, and only the pointer in `pk-sw-state` makes one active. The first save points at the empty slot before writing, so a half-written first copy is never active after a restart. Every reader (`fromShell`, `loadIndex`) goes through `activeShell/1`. | Holds |
| The sign-out wipe still removes everything | The kit's `caches` source deletes every cache named `pk-…`, so it also removes the second slot and the pointers in `pk-sw-state`. A save still running then writes into a cache that has already been deleted, as before. | Holds |
| A tab from an older deployment is refused with `reason: "reload"` | `pageMatches/4` and `factsMatch/2` | Holds, but see below |
| Optional files no longer delay readiness | The reply goes out before `keepOptional/2`, which is bounded by `NETWORK_WAIT_MS` (6 s) through an `AbortController` | Holds |
| 8 of 9 new tests fail on the previous code | Ran them against `1ae3a8db4`'s bundles | 8 fail (the three write faults, deployment, install facts, slow optional, `keepPage` request ids, dialog). This matches the claim. |
| Translations of the reload message | Nine locales filled, `en` empty like the rest of that catalogue, none fuzzy. `media_browser_offline_translations_test.exs` passes. | Holds |

### BUG - MEDIUM — The deployment check refused unchanged pages with `<noscript>` or `<template>` tags (fixed)

`pageMatches/4` scans the fresh HTML with a regex and requires each same-origin script or
stylesheet it finds to be in the tab's list. The tab builds that list from its document,
which never holds the content of `<noscript>` as elements while scripts run, and never holds
`<template>` content in the document. So a host page with
`<noscript><link rel="stylesheet" href="/nojs.css"></noscript>`, or a script inside a
`<template>`, got `reason: "reload"` on every download. Reloading cannot help, so the
folder could never be downloaded. A probe on `cbac041e3` confirmed it. The kit's own markup
has neither (its one `<noscript>`, in the Markdown editor, holds no tag), so only host
layouts are affected. The scanner now skips `<noscript>…</noscript>` and
`<template>…</template>` the way it skips comments. Tests: an unchanged page with each is kept,
and a changed script next to it is still refused. Both fail on `cbac041e3`. Not handled:
a `<template>` nested in a `<template>` is skipped only up to the first `</template>`.

### IMPROVEMENT - MEDIUM — An unchecked optional copy could never be replaced (fixed)

`keepOptional/2` returned without fetching when anything was already kept under the
address. Codex meant to stop an opaque answer from replacing a checked copy, but the rule
also stopped a checked answer from replacing an opaque one (perhaps an error page). That
copy then stayed until sign-out. The previous code rewrote a checked optional file on every
save. Now a checked answer replaces what is kept, and an opaque one is kept only where
nothing is kept yet. My earlier test ("an optional file that cannot be checked never
replaces one that could") still passes. The new reverse test fails on `cbac041e3`. The
guide is updated.

### Left as they are

- Every save copies the active slot whole, and the old slot stays until the next save, so
  the shell takes the space of two copies. Codex's guide and changelog say so. Shell
  entries are a handful of pages and scripts; photo packs are separate.
- A `link` whose `rel` lists `stylesheet` after another token, or an SVG `<script href>`,
  is read differently by the tab and the worker. I found neither in the kit's markup.

### Verification of the fifth follow-up

| Check | Result |
|---|---|
| The three new tests against `cbac041e3`'s worker | 3 fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,695 JS tests) | passed |
| `media_browser_offline_translations_test.exs` | 2 tests, 0 failures |

Only the worker, its tests and the guide changed, so the Elixir suite was not run again. Its
last full run was on `d644acf89`; since then Elixir has changed only by Codex's data attribute and
translations, which the gate compiles. Not run: `mix prerelease` (Codex ran it on
`cbac041e3`) and no real browser on my side.

## Sixth follow-up on 2026-12-20: Codex's fixes in `a5e77d42b`

Codex reviewed `8461c6789` and fixed two more problems itself in `a5e77d42b` (its section,
`a4c1f021d`). I re-read the change and re-ran its tests. Both fixes hold. Its new tag
scanner still read two kinds of SVG markup wrong, which I fixed in `5e59110b9`.

### What I checked in `a5e77d42b`

| Codex's claim | Checked | Result |
|---|---|---|
| A custom element such as `<template-panel>` no longer hides a live script, and nested templates and a `<textarea>` example are read right | The scanner now reads whole tags with their names, counts template depth, and skips the text content of `script`, `noscript`, `style`, `textarea`, `title`, `iframe`, `xmp`, `noembed` and `noframes`. Inline install facts are checked outside templates only. | Holds |
| A background refresh of an optional file cannot replace a file another saved page requires | `keepOptional/2` stores its entries under a request marked `x-pk-optional`, a header that exists only in Cache Storage and is never sent. `publish/3` copies keys with their headers. A URL whose kept entry is unmarked and not opaque leaves the refresh list, and a required save writes an unmarked entry. Matching is unaffected: the stored request headers count only for headers a response's `Vary` names. A refresh still running when another save switches slots writes into the slot that is no longer active. | Holds |
| 5 of 7 new tests fail on `c21e9c21f` | Ran the tests against `c21e9c21f`'s worker | 5 fail; all 54 pass on `a5e77d42b` |

### BUG - LOW — Two kinds of SVG markup misread by the deployment check (fixed)

Both were confirmed by probes on `a5e77d42b`. Neither pattern is in the kit's own markup,
so only host pages are affected.

- **A changed script was missed.** Inside `<svg>` (and `<math>`), `<title/>` closes itself,
  and `<title>`, `<style>` and `<script>` hold markup, not text. The scanner applied the
  HTML text rule, so `<svg><title/></svg>` swallowed everything up to the next
  `</title>`. A changed `<script src>` between it and a later SVG title was not compared.
  The tab then reported a folder ready with the old deployment's script.
- **An unchanged page was refused for good.** The scanner took `src` or `href` from any
  `script`, `link` or `base`. An SVG `<script href="/icon.js">`, which the tab does not
  list (it reads `script[src]`), was therefore required, and the page got `reload` on
  every download.

The scanner now counts `<svg>`/`<math>` depth and applies the text rule only outside it. It
reads a script's `src`, and a stylesheet's or `<base>`'s `href`. Tests: a self-closed SVG
title before a changed script, and an SVG script next to a page script that has a stray
`href`. Both fail on `a5e77d42b`. Not handled: HTML inside `<foreignObject>` follows the
SVG rule.

### Verification of the sixth follow-up

| Check | Result |
|---|---|
| The two new tests against `a5e77d42b`'s worker | 2 fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,704 JS tests) | passed |

Only the worker, its tests and the guide changed, so the Elixir suite was not run again.
No real browser was run on my side.

## Seventh follow-up on 2026-12-20: Codex's fixes in `0156dca53`

Codex reviewed `5e59110b9` and fixed two problems in `0156dca53` (its section,
`ba00bc7e2`). It committed in this checkout. Nothing after `c21e9c21f` was on GitHub when I
checked. Both fixes hold. A probe found one gap left in the scanner, for invalid SVG markup,
which I fixed in `d3005752b`.

### What I checked in `0156dca53`

| Codex's claim | Checked | Result |
|---|---|---|
| My `5e59110b9` dropped SVG scripts: the worker no longer compared them, and the tab never listed them, so an SVG `<script href>` was not kept | Right. The tab now lists every `script`, taking `src` for HTML and `href`, then `xlink:href`, for SVG (`namespaceURI`), and the worker reads the same attributes. That replaces my "do not compare SVG scripts" with "compare them on both sides". Extensionless URLs are covered, which Resource Timing alone missed. | Holds |
| HTML inside `<foreignObject>` caused endless reload prompts | The scanner now keeps a stack of namespaces: SVG and MathML, and HTML again at the integration points (`foreignObject`, `desc` and `title` in SVG; `mi`, `mo`, `mn`, `ms`, `mtext` and HTML `annotation-xml` in MathML). Raw text is skipped only in HTML. Attributes are read whole, so an example in a quoted value is not taken for a URL. | Holds |
| My self-closed SVG title fix still holds | My test still passes | Holds |
| New tests fail on `34d5a9ede` | Ran them against `34d5a9ede`'s bundles | 4 fail (foreignObject, SVG `href`, SVG `xlink:href`, the tab's SVG scripts) |
| Gate | `mix precommit` on `ba00bc7e2` | Passed, 1,708 JS tests |

`phoenix_kit.js` is now 551,752 bytes, 1,208 bytes under the 540 KiB budget in
`admin_split.test.cjs`. The next change to the public bundle will probably need the budget
raised.

### BUG - LOW — A changed script after an HTML element inside SVG was missed (fixed)

`<svg><div>x</div><script src="/build-2.js"></script></svg>` is invalid, but HEEx lets it
through. In the browser, the `<div>` ends the SVG ("rules for parsing tokens in foreign
content"), so the script after it is an HTML script with a `src`. The tab listed it, but
the scanner was still in SVG, read its `href` (none) and never compared it. A probe on
`0156dca53` reported a stale tab ready. The scanner now applies the HTML standard's list of
start tags that end foreign content (`font` only with `color`, `face` or `size`; the end
tags `</br>` and `</p>` too). It leaves SVG and MathML as the browser does, and ignores the
stray `</svg>` that follows. Tests: `<div>`, `<font color>` and `</p>` inside SVG, each
followed by a changed script, fail on `0156dca53`. A `<font>` with none of those
attributes stays in SVG; that test is a control and passes on both. Ordinary icon markup
(title, style, paths, `<use>`) was probed and is kept unchanged.

### Verification of the seventh follow-up

| Check | Result |
|---|---|
| The three breakout tests against `0156dca53`'s worker | 3 fail |
| `mix precommit` (compile with warnings as errors, unused dependencies, test compile, format, credo `--strict`, dialyzer, 1,712 JS tests) | passed |

Only the worker, its tests and the guide changed, so the Elixir suite was not run again.
No real browser was run on my side.

## Release on 2026-12-20

After the seventh follow-up, Codex committed one more scanner fix, `3cfadce29` (CDATA in
SVG and MathML, with `0773217ad`). Mistral's outside review then pointed out that the last
rounds were all one class of bug. The worker reads HTML with a regex scanner while the tab
uses the browser's parser, and the two keep disagreeing on unusual markup. I agreed. The
maintainer decided to release 3.13.0 with the scanner as it is and replace it in the next
release (`dev_docs/todos.md`, "Replace the offline worker's HTML scanner").

`3cfadce29` was taken without another round. It changes only how `<![CDATA[` is skipped,
and its tests pass. Its remaining misreadings are low severity and need unusual or invalid
host markup. They sit behind the documented rule that hosts version their asset URLs.

Readiness checks for the release:

| Check | Result |
|---|---|
| Host documentation | New `guides/offline-media.md` on HexDocs (switches, limits, the service worker and `stamp_identity/1`, CORS, `data-pk-offline-required`, versioned URLs and the reload, storage, logout, upgrading from 3.12). The CHANGELOG points to it. |
| CHANGELOG against `v3.12.0..HEAD` | Every change is covered. Added: the media viewer staying in Annotate on next/previous (`2c294acaa`). The two "Lib upgrades" commits change only `mix.lock`, which does not ship. |
| Gettext | `extract --check-up-to-date` was red only for line references. Re-extracted and merged: 0 new, 0 removed, 0 reworded. No fuzzy entries, and nothing untranslated in de, es, et, fr, it, pl, ru, uk or zh. |
| `mix precommit` | passed, 1,715 JS tests |
| Full suite on a scratch database | 102 doctests, 19,606 tests, 0 failures, 34 skipped, 1 excluded (`:requires_createrole`); database dropped |
| `mix prerelease` | 7/7 release checks passed. `deps.audit`: no vulnerabilities. `hex.audit`: no retired or advisory packages. Docs built with `guides/offline-media.md`, which is also in the package. ExDoc still warns 96 times about references to filtered modules. Tarball cleaned. |
