# PR #1113 — Offer the site's sign-in methods on any page

**Author:** timujinne · **State:** open (head `7abbe7e6c`) · **Reviewed:** 2026-12-21 against main `632dcb0b1`

**Verdict:** safe to merge. No bugs found; one pre-existing nitpick. The PR already has two review
rounds on GitHub, and their findings are resolved in this head.

## Checked, fine

- **The passkey works in a real browser on a page that is not the log-in page**, which the PR lists
  as not checked. Chromium with a virtual authenticator, on a stand-in LiveView at `/checkout` with
  no `handle_event`:
  - Nothing is sent before the click. After it, `passkey_options` and `passkey_sign_in` both go to
    the component (each frame carries its `cid`), never to the host LiveView.
  - A registered passkey ends on `return_to` with a session token and the remember-me cookie (the
    site default).
  - An unregistered one stays on the page, shows its message under the button, and sets no
    remember-me cookie.
- **Same security steps as before the move.** The challenge is cleared before anything is verified,
  the rate limit runs before the lookup, and the session is written only by `PasskeyLoginComplete`
  through the one-time token. `update/2` takes named assigns only, so the challenge cannot be set
  from outside.
- **`client_ip`** now comes from `client_address_from_socket/1` (`nil` when unreadable) instead of
  `extract_from_socket/1` (`"unknown"`). The limiter treats both the same.
- **Host check.** `own_host?/1` compares the page's host with the passkeys' `rp_id` and only decides
  what is shown; `check_relying_party/1` still pins the ceremony itself.
- **Registration page.** The magic-link button now also needs `allow_registration`, the rule its
  target page applies.
- **`return_to`** goes through `Routes.return_to_query/1` on links and `Routes.local_path?/1` in the
  component.
- **No other package in the workspace** refers to the old `passkey-sign-in` id or the hook name.

## Findings

### 1. NITPICK (pre-existing) — the one-time passkey token is in the request log

`RequestTimer` logs `/users/passkey/finish/<token>` in full, while `RequestLog` hides the handoff and
OAuth paths. The token is single use and lives 60 seconds, and that line is written after it is
spent, so the risk is small. Not this PR's to fix; adding the path to `RequestLog` would make the
three consistent.

## Verification

Tested together with #1112 and #1114, merged onto main in a scratch worktree: compile with warnings
as errors, format and `credo --strict` on the changed files clean; `sign_in_options_test.exs` and
`test/integration/phoenix_kit_web/users`, 499 tests, 0 failures; JS suite 1,714 pass. Dialyzer, the
full suite and the CSP browser harness were not run. The browser check used Chromium only.
