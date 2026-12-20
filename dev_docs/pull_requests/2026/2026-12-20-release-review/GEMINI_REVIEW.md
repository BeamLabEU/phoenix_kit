# Release review for 3.13.0 (Gemini review)

**Range:** `v3.12.0..d1605ad4d` (3.12.0 was published 2026-12-12) · **Reviewed:** 2026-12-20

## What the range holds

Release 3.13.0 includes:

| Area | Commits |
|---|---|
| PhoenixKit Console agent, live view, reports, V240, `PhoenixKit.Console` → `PhoenixKit.CLI` | `179c12def`..`48487b09b`, PR `#1108`, `db4b0ac4a`, `051e24cf4` |
| Modules page: two tabs (Installed / Available), disabled-module redirect, cross-session PubSub fix | `6225486fd` |
| Settings → API: MCP switch (`api_mcp_enabled`), Private API wording, Access section | `f72f91306`, `03a524574` |
| Permissions matrix: pinned role header and pinned section labels on mobile | `71db920f6`, `d6444e175` |
| Relationships between organizations (`PhoenixKit.Users.AccountLinks`, V241, `mutual`) | `590ef7c4a` |
| OAuth sign-in on Ueberauth 0.12 (`EnsureOAuthScheme`, `OAuthConfig.strategy_options/1`, missing-email handling) | `5197f345e` |
| Lockfile dependency upgrades | `4c301c894`, `d9f1436d3` |
| Release preparation, Console hold hardening, i18n, and HexDocs fixes | `051e24cf4`, `d1605ad4d` |

## Verdict

Ready for release after the fixes below. Migrations V240 and V241 (and their `ExpectedSchema` overlays and `chain_hash`), `AccountLinks` locking and permission checks, Ueberauth 0.12 callback-host and verified-email handling, the MCP switch, the Modules page refactor, the Permissions matrix sticky layout, and all 9 gettext catalogues (0 missing, 0 empty, 0 fuzzy, 0 placeholder mismatches) checked out clean.

Rechecking `PhoenixKit.ConsoleAgent` and the 3.13.0 docs surfaced 5 bugs/improvements in the Console agent and LiveView and 2 documentation inaccuracies, all fixed and covered by tests here.

## BUG - MEDIUM — `ConsoleAgent.normalize_console_url/1` accepted malformed URLs (fixed)

- **File:** `lib/phoenix_kit/console_agent.ex`
- **Cause:** `URI.parse/1` does not validate RFC 3986 syntax, so `"not a url"`, `"https://bad\r\nhost"`, out-of-range ports (`:0`, `:99999`), and URLs with `userinfo` (`https://user:pass@host`) passed normalization and were handed straight to `redirect(socket, external: ...)`.
- **Fix:** Switched to `URI.new/1` requiring `userinfo: nil`, non-empty `host`, `is_nil(port) or port in 1..65_535`, and lowercased scheme/host while keeping `http://localhost`, IPv6 brackets, and case-insensitive schemes working.

## BUG - MEDIUM — `confirm_linking/2` rollback could revert an already-succeeded active link (fixed)

- **File:** `lib/phoenix_kit/console_agent.ex`
- **Cause:** When the first check-in returned `{:error, reason}`, `first_check_in/2` updated any row with `status == "active"` back to `"awaiting_confirmation"` (and omitted `updated_at`). If a concurrent check-in had already succeeded and advanced `chain_current` / `last_success_at`, the losing confirmation attempt would revert an already confirmed link.
- **Fix:** Restricted the rollback `UPDATE` to `is_nil(l.last_success_at)` and stamped `updated_at: now()`.

## BUG - MEDIUM — `Items.answer/4` ran `:report` queries linked to the caller (fixed)

- **File:** `lib/phoenix_kit/console_agent/items.ex`
- **Cause:** `Items.collect_all/2` used `Task.Supervisor.async_nolink/2` so a collector killed by a linked child process failed only itself, whereas `Items.answer/4` still used `Task.async/1` and did not match `{:exit, _}`. A report query whose linked process exited abnormally would kill the caller instead of returning `{:error, :failed}`.
- **Fix:** Switched `Items.answer/4` to `Task.Supervisor.async_nolink(task_supervisor(), ...)` and added `{:exit, _} -> {:error, :failed}`.

## IMPROVEMENT - HIGH — Persist revocation/hold/forget in DB before disconnecting live sockets (fixed)

- **Files:** `lib/phoenix_kit/console_agent.ex`, `lib/phoenix_kit/console_agent/check_in.ex`
- **Cause:**
  - `ConsoleAgent.forget/2` disconnected the local live client and ran `notify_unlink/2` (an HTTP POST with up to a 20 s deadline) before deleting the link row, leaving the row active to check-ins or wakes on other nodes and allowing concurrent forgets to send duplicate `unlink` calls.
  - `CheckIn.handle/3` for `"revoked"`, `"forked"`, and `"quarantined"` called `Live.disconnect/1` before `write/2`, leaving a brief window where releasing the lease raced ahead of committing the paused/held DB state.
- **Fix:** `forget/2` now deletes the row first, disconnects the local live client, and sends `notify_unlink/2` only when `deleted > 0`. `CheckIn.handle/3` now writes the updated row state before calling `Live.disconnect/1`.

## IMPROVEMENT - MEDIUM — Settings → Console stale-link feedback and locale preservation (fixed)

- **File:** `lib/phoenix_kit_web/live/settings/console.ex`
- **Cause:**
  - `with_link/2` silently refreshed the page with no flash when an admin clicked an action on a link another admin had already forgotten (`current_link() == nil`), unlike other state changes which flashed `"The link changed meanwhile. Check it again."`.
  - `finish_callback/2` patched back to `Routes.path("/admin/settings/console")` without explicitly passing the socket's locale (`socket.assigns.current_path`).
- **Fix:** Flash `"The link changed meanwhile. Check it again."` (already translated in all 9 locales) when `shown` was present and `current_link()` is `nil`; patch back to `socket.assigns.current_path`.

## NITPICK — Stale Apple OAuth guide entries and `Crypto.decode/1` docstring (fixed)

- **Files:** `guides/oauth-and-magic-link-setup.md`, `lib/phoenix_kit/console_agent/crypto.ex`
- **Fix:** Removed stale `ueberauth_apple` / Apple Sign-In sections and updated outdated paths (`/admin/settings` → `/admin/settings/authorization`, `/users/log_in` → `/users/log-in`) in `guides/oauth-and-magic-link-setup.md`. Updated `Crypto.decode/1` doc from `"Decodes unpadded (or padded) base64url"` to `"Decodes unpadded base64url"` to match `padding: false`.

## Verification

- **Gettext catalogues:** Verified all 9 non-English locales across `default.po`, `errors.po`, and `phoenix_kit.po` — 0 missing, 0 empty, 0 fuzzy, 0 placeholder mismatches.
- **`mix precommit`:** Passed (compile with `--warnings-as-errors`, `deps.unlock --check-unused`, `test.compile`, `format --check-formatted`, `credo --strict` 0 issues, `dialyzer`, and 1,568/1,568 JS tests).
- **Release tests against PostgreSQL:** 582/582 passed across all 3.13.0 feature, migration (`v241_test`, `module_owned_tables_test`, `schema_prefix_test`, `prefix_migration_test`), and release-check test files (including new tests for all fixes above).
- **`mix prerelease`:** Verified clean after committing (7/7 release checks passed, package built and cleaned).
