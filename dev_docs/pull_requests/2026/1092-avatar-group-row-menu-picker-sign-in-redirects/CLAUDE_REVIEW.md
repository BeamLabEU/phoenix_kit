# PR #1092 — user_avatar_group, a row-menu value picker, a language slot, CTA styles and pick-by-ID; sign-in redirects and admin re-render queries

**Author:** mdon · **State:** merged as `e1c67d5e2` · **Reviewed:** 2026-12-05, the PR's own part `6b44726e5..c6411a2fc` (37 commits)

**Verdict:** sound. No critical or high finding. The sign-in work (magic link following its link,
`return_to` on sign-in pages, the carried email) holds up on every path read to its end: no
token, user or account-existence answer reaches the waiting page, and every redirect candidate
goes through `Routes.post_auth_path/2`. What was found is in the edges: a test that never ran
the code it named (finding 1), a listener-order slip in the row menu's touch handling
(finding 2), an approvals menu cache with no size bound (finding 3), and four small items. All
fixed on `main`, with tests, in the commit that carries this file, except where a finding says
"left".

**How it was reviewed.** I read the sign-in and magic-link part myself. The component part
(avatar group, people picker, row menu and its JS, `search_toolbar`, language switcher slot,
CTA) and the cache and pick-by-ID part were read by two review agents briefed with the PR only,
not with my conclusions; I checked every finding of theirs against the code before acting on
it. The PR's own tests (280 Elixir tests on a real database, 1392 JS tests) passed before any
change.

## Findings

### 1. IMPROVEMENT - MEDIUM — the test of `Notifications.shown?/0` with a boolean `false` never read the cache

- **Where:** `test/integration/notifications/upsert_kill_switch_test.exs`, "the menu's shown?/0
  reads the same off values as enabled?/0".
- **Problem:** `shown?/0` reads through the settings cache, but `DataCase` does not start the
  cache registry or the `:settings` cache. `PhoenixKit.Cache.put(:settings, …, false)` did
  nothing (it logged "unknown registry"), and every `shown?/0` call fell through to the
  database, which still held `"false"`. The assertion the test exists for (a boolean `false` is
  off too, the fix of `f545cb7c8`) passed whatever `shown?/0` did with a boolean.
- **Fix applied:** the test starts its own `PhoenixKit.Cache.Registry` and `:settings` cache
  (the recipe from CLAUDE.md), and checks that the boolean is really in the cache before
  asserting. Checked by mutation: with `shown?/0` reverted to `not in ["false"]` the test now
  fails; before, it passed.

### 2. IMPROVEMENT - MEDIUM — a long-press release on "Change status ›" opened the side list

- **Where:** `priv/static/assets/phoenix_kit_admin.js`, `ensureRowMenuListener`.
- **Problem:** `onSubmenuClick` was added as a capture `click` listener on `document` before
  `onRowDocClick`, which swallows the release click after a touch long-press and whose own
  comment says it must run first. Listeners on one node run in the order they were added, and
  `onSubmenuClick`'s `stopPropagation()` does not stop a listener on the same node.
- **Scenario:** long-press a `data-row-menu-context` row on a phone. The menu opens under the
  finger; if the finger lifts over a side-list entry, the release opened the list and moved
  focus into it, then the swallow ran and was used up. A release over a plain item did nothing,
  as designed, so only side-list entries were affected.
- **Fix applied:** the swallow listener is registered first. Test in
  `test/js/row_menu_context.test.cjs`, "a long-press release landing on a side-list entry is
  swallowed, not taken as a press", with a dispatcher that honours
  `stopImmediatePropagation()`; it fails on the PR's order.

### 3. IMPROVEMENT - MEDIUM — the approvals menu cache had no size bound

- **Where:** `lib/phoenix_kit/supervisor.ex` (the `:api_approvals_menu` child),
  `lib/phoenix_kit/api/approvals/menu_cache.ex`.
- **Problem:** one entry per viewer and per set of roles and permissions (the key holds the
  sorted lists themselves). `PhoenixKit.Cache` never sweeps an expired entry: it goes when its
  own key is read again or the whole cache is emptied by an approval change. Every scope
  refresh (a role switch, a permission edit) leaves the old key behind, so on a site that uses
  approvals but rarely changes one, entries pile up for as long as the node runs.
- **Fix applied:** `MenuCache.max_size/0` (5,000) passed to the child spec; the cache's own
  eviction handles the rest. The supervisor test asserts the option.

### 4. NITPICK — the approver's own next render could still show the old count

- **Where:** `lib/phoenix_kit/api/approvals.ex`, `broadcast/1`.
- **Problem:** the cache was emptied only by the listener process the broadcast wakes, which
  then casts to the cache. The page that just decided an approval renders once right after its
  event and could read the old count first. It corrected itself on the page's own reload.
- **Fix applied:** `broadcast/1` calls `MenuCache.clear/0` itself before broadcasting. The clear
  and the caller's next read are messages from one process to the cache, so they arrive in
  order. `clear/0` now does nothing, without a log line, when the cache is not running (tests,
  update mode), because `broadcast/1` runs in many places where it is not. Tests: "broadcast/1
  empties this node's cache before its caller reads again" (with the listener stopped, so only
  the new clear is measured) and "clear/0 does nothing, quietly, when the cache is not running".

### 5. NITPICK — `CTA.safe_action/1` raised on invalid UTF-8

- **Where:** `lib/modules/shared/components/cta.ex`.
- **Problem:** the `/u` regexes raise `ArgumentError` on a binary that is not valid UTF-8, so
  such an `action` crashed the page where the old component rendered. Only file-backed markup
  can hold one (Postgres text cannot).
- **Fix applied:** not valid UTF-8 means no link. Test added to "the action's scheme".

### 6. NITPICK — `Settings.get_logo_uuid_cached/0` had no `@spec`

Its sibling `get_project_title_cached/0` has one. Added.

### 7. NITPICK — `people_picker_test.exs` "is exported for modules" depended on load order (older than this PR)

`function_exported?/3` without `Code.ensure_loaded?/1` is false until something else loads the
module, so the test failed when it ran first. It came up while running the PR's people-picker
tests. Fixed with `Code.ensure_loaded?/1`.

## Left as they are

- **A picker locked to one type tells that a file of another type exists.** "That file is not
  an image." appears only for a file the picker could list apart from its type (same owner,
  folder scope and site library, live, not system-managed), so it reveals no more than the
  grid would with the type filter off. Deliberate and documented in the PR. A host that uses
  the type lock as an access rule would want one "No file with that ID" for both; not the case
  in core.
- **"The link will expire in 15 minutes."** on the magic-link page is fixed text while
  `magic_link_for_login_expiry_minutes` is configurable. Older than this PR; the page's new
  expiry timer and "expired" notice do follow the setting. Fixing the sentence needs a plural
  string in nine locales; left for a copy pass.
- **Who learns that a link was used.** Someone who requests a link for another person's
  address and keeps the page open sees "You signed in on another device or browser" if that
  person then uses the link, which tells them the address has an account. It needs the owner of
  the address to click a link they did not ask for, and the page never asks the database, so
  the handle in the address bar tells nothing later. Accepted.
- **Row-menu side list on touch hover.** The list also shows on `group-hover/pksub`; Tailwind 4
  (which daisyUI 5 requires) puts `group-hover` behind `@media (hover: hover)`, so a sticky
  touch `:hover` does not keep it open. No change.
- **Inline row menus ignore `:trigger` and draw a side list as a hover-only `<li>`.** Documented
  as dropdown-only. No change.

## Checked and fine

- **Magic link.** `request_magic_link/2` rate-limits before the lookup; an address with no link
  gets a random UUIDv7 request id, the same sentence and the same encrypted `?request=` handle.
  The handle is `Phoenix.Token.encrypt`ed with its own salt and a one-day age; stages 1 and 2
  ("used", "still not signed in") are minted only by the server after a real broadcast. The
  broadcast carries a re-sanitised `return_to` and nothing else, is sent only when
  `log_in_user/3` actually issued a new session token (a refused account sends nothing), and
  the waiting page gets a session only from its own browser's cookie on a full reload. The
  expiry timer is never negative. `redeem_magic_link/1`'s new `{:ok, user} =` match is safe:
  `confirm_user_if_needed/1` returns `{:ok, _}` on both branches.
- **`return_to` on sign-in pages.** `maybe_redirect_authenticated/3`, the two on_mount hooks
  and `redirect_if_user_is_authenticated/2` pass `?return_to=` and the session's
  `user_return_to` as candidates to `Routes.post_auth_path/2`, which keeps local paths only and
  no sign-in page, so no open redirect and no loop.
- **Carried email.** Validated in and out by one rule (`EmailCarry`), byte size checked before
  length, HEEx-escaped, patched out of the address bar on the connected mount. The login form's
  input-level `phx-change` serialises that input alone (LiveView sends only the named field for
  an input-level binding), so the password does not cross the socket; the form stays a POST.
- **Admin chrome caches.** Every write path for `project_title`, the two logo keys, `site_url`
  and `notifications_enabled` drops the cached key; the fallbacks match the uncached readers;
  `Notifications.enabled?/0` stays a fresh read for sending. The approvals cache key holds the
  user uuid and the roles and permissions themselves, so a narrowed (active-role or acting)
  session gets its own entry; fills are checked against the cache's generation; with the cache
  down every read goes to the database and the badge/tab code catches raises and exits. The
  query-budget test counts queries from every process, and an extra probe confirmed the sidebar
  really re-renders on each event.
- **Pick-by-ID.** `visible_file?/3` applies the grid's filters exactly (trashed, system-managed,
  user/private/hidden libraries excluded, owner, folder subtree and links, type); unknown and
  out-of-scope IDs get the same message and the same queries; a malformed ID or a forged event
  with `allow_id_entry` off is refused. The form has a unique id; `data-pk-keep-escape` is a
  declared handler in the guarded section (no inline handler, no second listener).
- **Components.** `user_avatar_group/1` renders spans only, literal classes, a non-empty
  `aria-label`, one face per uuid, translated plurals. `language_switcher` without the slot is
  byte-identical; with it, `:tabs` becomes a `role="group"` of pressed buttons. `CTA.safe_action/1`
  was probed with 33 inputs (control characters, entity-encoded and mixed-case schemes,
  `data:`, `vbscript:`, `blob:`): none links where a browser would run a script. The table row
  menu's existing ⋮ markup is unchanged; `MagicLinkWait` is in the public bundle and in
  `admin_split`'s lists.

## Also in the follow-up commit

- **Gettext references.** The PR's catalogues were filled by hand and their `#:` line references
  had gone stale, so `mix gettext.extract --check-up-to-date` failed. A full `extract` + `merge`
  round trip changed only reference lines; 0 untranslated and 0 fuzzy in the nine locales, and
  the check passes.

## Not checked

- A browser. The touch long-press fix (finding 2) is covered by the JS test only.
- A clean full run: see below.

## Verification

On the tree with the fixes, 2026-12-05:

- `mix precommit`: exit 0 (compile with warnings as errors, `deps.unlock --check-unused`,
  `test.compile`, format check, `credo --strict`, dialyzer, 1393 JS tests).
- The PR's own test files plus `csp_inline_tags`, before the fixes: 280 tests, 0 failures, on a
  real database. After the fixes, the touched files (`upsert_kill_switch`,
  `approvals_menu_cache`, `cta`, `row_menu_context`) pass, and findings 1 and 2 were checked to
  fail without their fixes.
- `mix test` on the shared test database: 102 doctests and 18837 tests, 20 failures, 34
  skipped, 1 excluded (`:requires_createrole`). The 20 are in `ClientsResolveTest`,
  `ClientsTest`, `OAuth.RegisterTest`, `CimdFlowTest`, `ApprovalFlowTest` and
  `RegistrationTest` (`get_first_user*`), none of which this PR or the fixes touch, and each
  sees rows it did not insert: 9–10 OAuth clients where the test made 0–1, and a "first user"
  whose UUIDv7 is about three hours older than the test's. The tests run in a rolled-back
  sandbox, so those rows were committed to the shared database by another run; the two files
  fail the same way on their own. They need a scratch database, not a code change.
