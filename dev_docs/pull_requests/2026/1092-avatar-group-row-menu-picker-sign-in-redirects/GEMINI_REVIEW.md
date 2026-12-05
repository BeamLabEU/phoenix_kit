# PR #1092 — user_avatar_group, a row-menu value picker, a language slot, CTA styles and pick-by-ID; sign-in redirects and admin re-render queries

**Author:** mdon · **State:** merged as `e1c67d5e2` (follow-up `dac7e79fb`) · **Reviewed:** 2026-12-05 at `45d9e31f4`

**Verdict:** Solid implementation across all feature areas (magic-link tab following, `return_to` handling, carried email, admin chrome caches, `user_avatar_group`, `table_row_menu` value picker/submenu, `language_switcher` slot, CTA styling/sanitization, and media pick-by-ID). Review of the merged tree surfaced 3 medium bugs, 1 medium improvement, and 1 nitpick — all fixed with tests.

## Checked, fine

- **Magic-link security & anti-enumeration:** `request_magic_link/2` rate-limits before lookup; unknown and service accounts produce random UUIDv7 request IDs with identical copy and encrypted `?request=` handles. Stage 1/2 tokens are server-minted only, and `broadcast_redeemed/2` re-sanitizes `return_to` and carries no token or user.
- **Sign-in `return_to` resolution:** All 8 auth LiveViews pass `(socket, params, session)` to `Auth.maybe_redirect_authenticated/3`, and the plug and `on_mount` hooks route candidates through `Routes.post_auth_path/2`.
- **Admin chrome caches:** `MenuCache.pending_count/2` keys on `{:pending, user_uuid, sorted_roles, sorted_permissions}`, matching everything `Approvals.pending_count/1` reads from `Scope` (`Scope.owner?/1`, `Scope.can?/2`, `Scope.user_uuid/1`), is bounded by `max_size: 5_000`, and clears synchronously in `Approvals.broadcast/1` before cluster broadcast. `Notifications.shown?/0` uses cached reads with the same false values as `enabled?/0`, while `enabled?/0` stays uncached for sending.
- **Pick-by-ID (`MediaSelectorModal`):** `visible_file?/3` mirrors `load_files/2` filters exactly (live, non-system-managed, site libraries only, user scope, folder subtree/links, type filter). Forged `submit_id_entry` payloads and `allow_id_entry: false` / `browse: false` are safely handled.
- **Components:** `user_avatar_group/1` deduplicates by UUID, handles `extra={0}` and `max={0}` cleanly, and uses translated plurals. `language_switcher/1` drops `tablist`/`tab` roles to `group` + pressed buttons when `:item_extra` is present. `CTA.safe_action/1` handles invalid UTF-8, control characters, and character references safely.

## Findings

### 1. BUG - MEDIUM — Escape on an open `RowMenu` (or its submenu) leaks to a surrounding `<dialog>` or `phx-window-keydown`

- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`RowMenu._onKeydown`)
- **Problem:** PR #1092 mounts `<.table_row_menu>` inside `MediaSelectorModal`'s `<dialog>` (`media_selector_modal.html.heex`) and adds submenu Escape handling to `RowMenu._onKeydown`. When Escape is pressed on the top-level row menu, `_onKeydown` calls `this._close(); this.trigger.focus();` without `e.preventDefault()` or `e.stopPropagation()`. Inside a modal `<dialog>`, the unhandled Escape also triggers the browser's dialog cancel action, closing the whole `MediaSelectorModal` instead of just the ⋮ menu. Furthermore, neither Escape branch stopped propagation, so Escape also bubbled to `window` and fired any `phx-window-keydown` Escape handler (e.g. `MediaBrowser`'s `exit_select_mode`).
- **Fix applied:** Added `e.preventDefault()` and guarded `e.stopPropagation()` to both Escape branches in `RowMenu._onKeydown`. Added regression test in `test/js/row_menu_submenu.test.cjs`.

### 2. BUG - MEDIUM — `EmailCarry.drop_from_address/1` crashes LiveView on a non-local `uri` path (e.g. `//users/log-in?email=...`)

- **Where:** `lib/phoenix_kit_web/users/email_carry.ex` (`drop_hook/3`)
- **Problem:** `drop_hook/3` parsed `uri` and passed `path` straight to `Phoenix.LiveView.push_patch/2` without checking `Routes.local_path?(path)`. Because Plug splits `path_info` and drops empty segments, a request to `//phoenix_kit/users/log-in?email=max@example.com` still mounts `Login` with `URI.parse(uri).path` equal to `"//phoenix_kit/users/log-in"`, causing LiveView's `validate_local_url!/1` to raise `ArgumentError` and crash the LiveView on connect.
- **Fix applied:** Guarded `drop_hook/3` with `if Routes.local_path?(path)`, returning `{:cont, socket}` when not local (matching `MagicLink.request_path/3`). Added integration test in `test/integration/phoenix_kit_web/users/email_carry_test.exs`.

### 3. BUG - MEDIUM — `MagicLink` expiry-vs-redemption race mints an undecryptable `?request=` handle

- **Where:** `lib/phoenix_kit_web/users/magic_link.ex` (`handle_info({:magic_link_redeemed, return_to}, socket)`)
- **Problem:** Line 330 guarded `if socket.assigns.request_id` before unsubscribing (acknowledging `:magic_link_request_expired` can clear `request_id` to `nil` just before an in-flight `:magic_link_redeemed` is processed), yet unconditionally called `encrypt_request(socket, request_id, issued_at, 1)`. With `request_id == nil`, the minted token contains `"r" => nil`, which `decrypt_request/2` rejects as `:error`, putting a broken `?request=` parameter into the redirect URL.
- **Fix applied:** Only include the `{"request", encrypt_request(...)}` param when `is_binary(request_id) and is_integer(issued_at)`; otherwise redirect to `request_path(socket, return_to, [])`, which still performs the full reload so a valid browser session signs the user in. Added integration test in `test/integration/phoenix_kit_web/users/magic_link_follow_test.exs`.

### 4. IMPROVEMENT - MEDIUM — `RowMenu.updated()` drops `data-flip` / `data-up` placement on hover-opened submenus

- **Where:** `priv/static/assets/phoenix_kit_admin.js` (`RowMenu.updated`)
- **Problem:** When a live patch swapped the items of an open row menu, `updated()` skipped submenus without `data-open` (`if (!kept[si].open) continue;`). A submenu currently shown via CSS `:hover` lost its `data-flip` and `data-up` placement attributes until the pointer left and re-entered, causing it to jump off-screen on edge rows.
- **Fix applied:** Restore `data-flip` and `data-up` for all submenus across patches, while calling `markSubmenu(..., true)` only when `kept[si].open`. Added test in `test/js/row_menu_submenu.test.cjs`.

### 5. NITPICK — `table_row_menu_choice/1` kept `phx-*` / `data-confirm` attributes on `disabled={true}` choices

- **Where:** `lib/phoenix_kit_web/components/core/table_row_menu.ex` (`table_row_menu_choice/1`)
- **Problem:** `choice_rest(@rest, @selected)` stripped `phx-*` and `data-confirm` for `selected={true}`, but left them rendered on `disabled={true}` unselected choices.
- **Fix applied:** Changed to `choice_rest(@rest, @selected or @disabled)` and extended `test/phoenix_kit_web/components/core/table_row_menu_test.exs`.

## Verification

On the tree with the fixes, 2026-12-05:

- `mix precommit`: exit 0 (`compile --warnings-as-errors`, `deps.unlock --check-unused`, `test.compile`, format check, `credo --strict` — 0 issues across 2371 files, `dialyzer`, 1401/1401 JS tests passing).
- PR #1092 and #1093 Elixir unit and integration tests on PostgreSQL (16 test files, 407 tests total): all pass (with `AdminChromeQueryBudgetTest` run non-TTY because `KeyTestSupport.write_setting/1` does not strip PTY ANSI sequences).
