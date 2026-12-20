# PR #1109 — Add Media offline: Go offline in the account menu, the page keeps working with no connection

**Author:** alexdont · **State:** open, merged onto `main` (PR head `872bc6bc5`, 11 commits) · **Reviewed:** 2026-12-20

**Verdict:** sound in design, merged with three fixes. The service worker is careful about whose copies
it answers: it takes the person from the server's `x-pk-user` header, never from a page's message,
and keeps a page only when the server's answer names the same person. The folder API applies
Media's own access rule, including restricted viewers. The PR was written before `main` gained the
Offline mode switch (d180c3b9e, offline mode limited to roles). Its new doors asked only the site's
switch, so a person outside the chosen roles still got Go offline and the folder API. That is the
main fix.

## Merge

The PR conflicted with d180c3b9e in `lib/phoenix_kit/offline.ex`, the offline guide and every
`.po` file:

- `offline.ex`: kept both sides. Main's setting-backed `enabled?/0` / `available?/0` and per-person
  API, and the PR's `worker_on?/0`, `worker_script/0`, `stamp_identity/1` and logout words.
- Guide: kept main's "Turning it off, or taking someone out of the roles". Its paragraph now says
  what a logout forgets since this PR (the kept pages, downloads and Etcher's copies) and that the
  worker stays registered.
- `.po` / `.pot`: the PR only adds entries (43 per file), so each file is main's version plus those
  entries. There were no duplicate msgids.

## Findings

### BUG - HIGH: the new offline doors ignored the roles offline mode is limited to — fixed

`AccountMenu.go_offline_item/1` and `offline_status/1` asked `Offline.available?/0`, the site's
switch alone. `OfflineFolders.enabled?/0`, which guards `manifest/3`, `summary/2` and the shapes
read/write behind `GET/PUT /api/media/offline/...`, asked the same. With offline mode limited to
roles on Settings → General:

- someone outside them saw "Go offline";
- they could download a folder's manifest and write shapes through the API.

That is exactly what the setting exists to stop.

Fix:

- `OfflineFolders.enabled_for?/1` (`Offline.available_for?/1` plus the Media setting) is now the
  check in all four entry points.
- Both account-menu components take a required `scope` and ask `available_for?/1`. The four call
  sites pass the page's scope.
- Tests:
  - `offline_folders_test.exs` "offline mode limited to roles: refused to someone outside them"
    covers manifest, summary, shapes and the allowed case.
  - `account_menu_go_offline_test.exs` covers the menu row and the status, with a primed settings
    cache.

### BUG - MEDIUM: the media browser's offline marker could never render with roles set — fixed

The browser rendered `OfflineMarker` with a hand-built `%Scope{user: user, authenticated?: true}`.
That scope has no roles, so with a role list `available_for?/1` answered false for everyone, an
Owner included. The browser now builds the scope once (`assign_offline_folders/1`: the host's
`phoenix_kit_current_scope`, else `Scope.for_user/1`) and uses it for both the menu decision and the
marker.

### BUG - MEDIUM: the worker cut any same-origin GET at 6 s right after it woke — fixed

Until the worker had read its index (on every wake-up, since browsers stop idle workers), its fetch
listener answered every same-origin GET with `withTimeout(fetch(request))`, a 6-second limit meant
for kept copies. The worker's scope is `/`, so the limit also hit:

- a host page's slow API call;
- LiveView's long-poll GET, which is held open on purpose.

Either one failed after 6 s when it happened to be the first request after a wake. The cold-start
branch now applies the warm rule once the index is read:

- what a download or a kept page holds is answered as before;
- anything else goes to the network with no time limit (`passThrough/1`), then to Etcher's copy.

Test: "before the index is read, a request nothing holds is not cut at the network wait". It fails
on the PR's worker.

### IMPROVEMENT - MEDIUM: `manifest/3` and `summary/2` query once per file and per folder — not fixed

`drawings/1` calls `MediaCanvasViewer.offline_shapes/1` once per picture, and
`visible_subfolders/3` / `pack_folders/4` call `viewer_can_see_folder?/3` once per subfolder. The
`max_files` cap (default 300, ceiling 2000) bounds it. A download is one click, so this does not
block anything, but a batched shapes read would remove up to ~2000 queries from one request.

### NITPICK: the worker and `x-pk-user` follow the site switch, not the person

`worker_on?/0` and `stamp_identity/1` are site-level, so the worker is served and pages are stamped
for people outside the roles too. That is harmless: nothing is kept until a page that renders the
marker asks, and the marker is per person. Recorded so nobody "fixes" it into a per-request scope
build.

### NITPICK: every logout click is held, on every site

`onLogoutClick` asks the sources (an IndexedDB listing) before any logout, offline mode on or off.
Each source is bounded by 4 s and the common case answers at once, so this is acceptable. A site
that never turned offline on could skip it via the marker, but there is no marker on most pages.

## Checked and holds

- **Folder access.**
  - `open_folder/2` refuses a trashed folder.
  - A user library needs `Libraries.can_read_library?/2`; any other library needs `media`.
  - A restricted viewer's `viewer_uuid` reaches every listing.
  - A folder they may not open is the same 404 as a missing one.
  - The shapes write uses the viewer's own rule (`annotation_row_writable?/2`).
- **Private files.** Manifest URLs are minted with `private:` per library, so a private library's
  pictures get time-window tokens. The worker answers them from the person's own pack whatever the
  token, which is the point offline. The pack is per person and wiped at logout.
- **Whose copies.**
  - `x-pk-user` is set only on HTML responses, after the current user is known.
  - `"anon"` makes the worker forget the person.
  - A kept page is stored only when the server's answer names the person the worker holds.
  - Caches are `pk-shell:<person>` / `pk-pack:<person>:…`.
- **CSRF.** The `PUT` of shapes sends `x-csrf-token`, and the routes sit in the browser pipeline
  beside the burn `POST`.
- **Settings.** The three `storage_offline_*` keys are written by the Media settings page through
  `update_setting/3` with the actor. The form clamps them to the ceilings, and `positive_setting/3`
  clamps them again when read.
- **CSP.** No inline handlers or scripts were added. The worker is served as a file
  (`AssetsController`, `no-cache`, `service-worker-allowed: /`).

## Run

- Fixes: f7120547d ("Fix Media offline ignoring the roles offline mode is limited to, and the
  worker's cold-start time limit").
- On the merged tree with the fixes:
  - `mix compile --warnings-as-errors` passes.
  - `mix test.js`: 1639 tests, 0 failures.
  - `mix test` over `test/phoenix_kit_web/components/`, `offline_folders_test.exs`,
    `offline_foundation_test.exs` and `offline_mode_setting_test.exs`: 2232 tests, 0 failures.
  - The full suite and `mix precommit` were run after all three PRs; see #1111's review.

Not checked here: a real browser and device. The PR reports runs on Chromium with the socket really
cut, and on the Android tablet with the meter.
