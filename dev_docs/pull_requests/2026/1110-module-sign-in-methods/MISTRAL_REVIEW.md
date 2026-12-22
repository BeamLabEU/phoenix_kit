# PR #1110 — Let a module add its own sign-in method to the log-in and registration pages

**Author:** timujinne · **State:** merged at `1ddeddb74` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** clean — no new findings. Verified at HEAD: `for_page/2` is called in `mount`
on the log-in and registration pages only, after the signed-in redirect; passkey is gated
on socket + `own_host?` + `Passkeys.enabled?()`, with the rate limit before
`Passkeys.authenticate`; `return_to_query/1` checks `local_path?/1` +
`URI.encode_query`; the hook alias is `PasskeySignInComponent`; the `c:sign_in_methods/0`
callback and its first-Owner / rate-limit / `return_to` contract docs are present
(`module.ex`); `SignInMethod` validation is fail-closed with rescue **and** catch; no
other LiveView calls `for_page` (full `live/` scan).

## Recorded nitpicks (still present, as the earlier review recorded)

- The locale-less button href (`Routes.path(method.path, locale: :none)`).
- Duplicate ids are dropped globally before the page filter (`ModuleRegistry.drop_duplicates`).
- `warn_once` lives on `:persistent_term` for the node's lifetime.

## Cross-reference

The #1113 review in this batch fixed a trap in the same public API: `for_page/2` ignored
`scope:` whenever `socket:` was given, so the signed-in guard and the modules' `:visible`
checks never saw a host page's scope. The fix (scope fallback + `SignInMethod.for_socket/3`)
covers this PR's callback consumers too.
