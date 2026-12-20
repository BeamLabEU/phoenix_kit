# PhoenixKit 3.13.0 release review — Codex

## Follow-up on 2026-12-20 at `d3fdc9dd7`

**Hold 3.13.0.** Offline Media can show a previous account's page, lose
acknowledged edits and mark stale or incomplete downloads ready. Offline
mode defaults to off, but sites that already enabled offline annotations
in config pick up the new worker on upgrade. The findings below are open.

I reviewed `d1605ad4d..d3fdc9dd7`, starting at the last package check so
the Console changes in `0c91a89d5` are included. The range also covers the
API switches and organization search, offline mode and Media (#1109),
module sign-in methods (#1110), storage, geolocation, dashboard navigation
and recorder changes (#1111), the post-merge fixes and the usage rules.
V176 only changed a documentation link. The manifest hash was updated
and the schema still ends at V241.

### BUG - HIGH — Offline copies and pending edits can follow the wrong account

The [worker](../../../priv/static/assets/phoenix_kit_offline_sw.js#L146)
checks that *someone* is signed in, then looks up the URL in the shared
`etcher-offline-v1` cache. In the worker harness, A kept a page through
Etcher, a network navigation identified B, and an offline navigation to
that URL returned A's HTML with A's `x-pk-user`. Switching accounts does
not log out. The opposite failure occurs on first registration. Etcher
reported one page kept and zero failures, but the first offline reload
failed because the worker had never observed a navigation to learn A's
identity.

The [sync loop](../../../priv/static/assets/phoenix_kit_admin.js#L12716)
selects pending `file:<uuid>` keys across the device without an owner check.
The page harness sent a GET and PUT for a drawing outside the current pack.
If B can also edit that file, A's changes can be submitted as B. The server
checks B's permission but receives no identity for the author of the
offline work.

Bind Etcher's kept pages, pending drawings and thumbnails to the account
that saved them. Learn that identity from the network response on the first
keep, reject mismatched copies and check the owner again on sync. Test a
first offline reload and a switch between two accounts that share a file.

### BUG - HIGH — Two successful saves can lose a drawing

I simulated two devices reading the same empty drawing and each adding a
different rectangle. Both calls to `OfflineFolders.save_shapes/3` returned `:ok`.
PostgreSQL held only the second rectangle. The client merges against its GET, but
[`save_shapes/3`](../../../lib/phoenix_kit_web/components/media_canvas_viewer.ex#L1903)
reloads the rows at PUT time. [`sync_annotations/3`](../../../lib/phoenix_kit_web/components/media_canvas_viewer.ex#L1551)
then deletes every current row absent from the submitted list, including
additions the device never saw.

Return a revision with the GET and compare it atomically with the write.
On a conflict, keep the local changes pending and repeat the merge. Cover
an intervening addition, edit and new comment thread.

### BUG - HIGH — An interrupted refresh can label old bytes as the new version

I connected the pack downloader to the worker harness, cached version A,
then took the network offline after obtaining a manifest for B.
[`file()`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L201)
returned A as a fallback. [`fetchFile()`](../../../priv/static/assets/phoenix_kit.js#L12621)
wrote those bytes with `x-pk-v: B` from the manifest. The refresh reported
success and the next attempt fetched zero files. A viewer can now draw on
the wrong revision even after reconnecting.

Require the requested version for a download. Keep the older fallback for
display only, and leave the refresh pending until the correct bytes arrive.

### BUG - HIGH — Media reports success without a usable offline page

[`MediaOffline.views`](../../../priv/static/assets/phoenix_kit_admin.js#L11995)
silently skips failed requests and missing viewer or folder elements.
[`download`](../../../priv/static/assets/phoenix_kit_admin.js#L12045)
reports success as soon as the files are stored, without waiting for
`keepPage`. With both view requests failing and no worker available, the
hook returned success. The pack had `complete: true`, one image and no
viewer or folder HTML.

Check that every requested view is present and wait for the worker to
confirm the page and required assets. Keep incomplete packs retryable and
withhold the ready badge until those checks pass.

### BUG - MEDIUM — Offline Media ignores a module's library listing choice

In PostgreSQL, a hidden system library with the default `:none` listing
returned false from `Libraries.listed_for?/2` for an Admin. Offline summary,
the manifest with one picture and the shapes read all succeeded for that
same scope. [`may_open_library?/2`](../../../lib/modules/storage/offline_folders.ex#L201)
checks the Media permission and trash status but skips the
[listing rule](../../../lib/modules/storage/libraries.ex#L302).
This is a mismatch with what Media offers. The Admin already has direct
file access. Apply the listing rule before the viewer filter and cover
`:none`, `:admins`, `:uploaders` and `:own_only` on both paths.

### BUG - MEDIUM — An uncached navigation still fails after six seconds

`f7120547d` fixed a cold worker cutting off long-poll requests.
[`navigation()`](../../../priv/static/assets/phoenix_kit_offline_sw.js#L181)
still applies the deadline to every navigation under the kit prefix.
An uncached page taking 6.2 seconds failed at six seconds in the harness.
With a root prefix this includes host pages. If there is no usable cached
response, keep waiting for the original request.

### BUG - MEDIUM — A downloaded folder has only one browsable page

[`folderPage()`](../../../priv/static/assets/phoenix_kit_admin.js#L12020)
drops `page` and keeps one listing per folder. Offline clicks reject the
pagination bar's `set_page` event and [Next and Previous](../../../priv/static/assets/phoenix_kit_admin.js#L12519)
use only cards in the DOM. With 26 downloaded pictures and 25 cards, the
page harness showed “Needs a connection” for page two. Pressing the right
arrow on picture 25 left picture 25 open.

Keep all listing pages or build navigation from the downloaded items.

### IMPROVEMENT - MEDIUM — Correct the host guidance before release

- [Usage rules](../../../usage-rules.md#role-management) recommend
  `assign_role/3` and passing `actor:`. The third argument is the user
  credited with the change. Show `Roles.assign_role(user, name, admin, actor: admin)`
  so [the role check](../../../lib/phoenix_kit/users/roles.ex#L102) runs.
  The database examples also still refer to `user_id` and a default
  foreign key to `id`. The current tables use `user_uuid` and `uuid`.
- The [3.13.0 notes](../../../CHANGELOG.md) cover the switch but omit the
  folder download and logout behavior, the new Etcher minimum of 0.33.0,
  `sign_in_methods/0` and the change to HTTPS geolocation providers.
  The [offline guide](../../guides/2026-12-11-offline-foundation.md)
  still opens by saying nothing uses the feature.

### Follow-up verification

| Check | Result |
|---|---|
| Full PostgreSQL suite, `PGPOOL=20 mix test --max-cases 8 --seed 608469` | 102 doctests, 19,595 tests, zero failures, 34 skipped and one excluded because the role lacks `CREATEROLE`. The four earlier timeouts did not recur. |
| Changed Elixir test files | All 458 tests in 24 files passed serially with seed `608469`. |
| `mix precommit` | Passed, including all 1,639 JavaScript tests. |
| Translation catalogues | All 50 new singular messages had nonempty translations and matching placeholders in each of the nine translated locales. |
| `mix prerelease` | Passed on clean `d3fdc9dd7` after the draft triggered the first run's clean-tree check. All seven release checks passed, including the 107-file chain and package contents. ExDoc still warns about hidden and filtered references. The task removed the tarball. |

I ran the additional PostgreSQL cases and Node harness checks from temporary
files outside the repository. The JavaScript checks used the repository's
simulated browser and worker environments. I did not run a real browser
or Bluetooth device. This follow-up changes the review document only.

## Original review on 2026-12-20

The review began at `5197f345e` and covered changes
since `v3.12.0`. The final package check ran at `d1605ad4d`. The later Console
changes in `0c91a89d5` are covered in [Gemini's review](GEMINI_REVIEW.md).

### Verdict

All seven release checks passed on the reviewed revision. The full PostgreSQL
run had four timeouts. All four passed on a serial rerun with the original
seed. The parallel run remains a reliability concern.

The review covered the Console agent and CLI rename, V240 and V241,
organization relationships, the API and MCP switches, the Modules page,
the permissions matrix, OAuth sign-in, translations and Hex packaging.

### Findings fixed in `051e24cf4`

#### BUG - HIGH — Console sharing could resume before the console released a hold

A failed heartbeat replaced a fork or quarantine verdict with `error`.
Pausing locally could also overwrite the verdict. The next check-in could
then include shared data. A socket running on another node could renew its
lease because the disconnect message only reached the local node.

The agent now preserves the hold during failures and pause/resume. Live
lease acquisition, renewal, reconnects and data collection all check the
stored verdict. The first acknowledged heartbeat clears the hold.

#### BUG - MEDIUM — Stale Console actions could change a newer link state

An old confirmation could reactivate a paused link. An old pause or resume
could override a revocation. A settings update could raise after another
administrator forgot the link. State changes now check the stored status
and last reply in the update, and a missing row returns `{:error, :gone}`.

Five regression tests in `test/integration/console_agent_test.exs` cover
these cases, including a late failure and a lease held by another node.

#### IMPROVEMENT - HIGH — The nginx examples left a forwarded header unchecked

PhoenixKit gives a trusted proxy's `X-Forwarded-Host` precedence over `Host`.
The original examples set only `Host` and the forwarded scheme for OAuth.
The README and [OAuth guide](../../../guides/oauth-and-magic-link-setup.md#reverse-proxy-configuration)
now set `proxy_set_header X-Forwarded-Host $host;` and advise accepting only
the site's public hostnames. Existing deployments need to update nginx
themselves. The examples were checked in generated HTML, without a live
nginx deployment.

#### IMPROVEMENT - MEDIUM — Console translations were present but empty

The Gettext extraction check passed with 82 blank Console messages in each
of nine translated locales. Filled all 738 entries and checked placeholders
for all 161 new singular messages in each locale. Added
`test/phoenix_kit_web/live/settings/console_translations_test.exs` to check
the Console page against the template and every translated catalogue.

### Release documentation

The release notes now cover Console enrollment, the deprecated
`PhoenixKit.Console` delegates, the migration steps and OAuth upgrade behavior.
Commit `d1605ad4d` fixed broken HexDocs references, including the changelog
link, callback links and references to removed functions. ExDoc still warns
about references to hidden functions and filtered modules.

### Verification

| Check | Result |
|---|---|
| Full PostgreSQL run, seed `608469`, eight cases | 102 doctests, 19,453 tests, four failures, 34 skipped, one excluded because the role lacked `CREATEROLE` |
| `mix test --failed --max-cases 1 --seed 608469` | All four passed. Two queries had timed out and two tests had timed out loading modules. |
| Focused reruns | 224 tests passed in isolation. A later 143-test run passed, including OAuth, Console, translations, V240, V241 and named-schema migrations. |
| `mix precommit` | Passed, including 1,568 JavaScript tests |
| `mix prerelease` | Passed production compilation, quality checks, audits, docs and local Hex build. All seven release checks passed, including the 107-file migration chain and package contents. The task removed the tarball. |
