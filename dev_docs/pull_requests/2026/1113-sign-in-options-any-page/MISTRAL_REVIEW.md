# PR #1113 — Offer the site's sign-in methods on any page

**Author:** timujinne · **State:** merged at `66a23af0d` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, including the two post-merge fix commits: the stale-bundle-safe hook rename and
the dialyzer fix in the host check)

**Verdict:** the feature is in good shape. Verified clean: the stale-bundle hook rename
(`PasskeySignInComponent` registered next to the legacy `PasskeySignIn`; an unknown hook
only logs and returns in LiveView, so an old bundle fails silent); the signed-in guard; the
host check not bypassable by a forged `Host` header (display only — `authenticate/2`
re-pins `check_relying_party/1` against config); `return_to` threading across all five
emitted links (including `"/\t/evil.example"`); `Routes` helpers everywhere; the hook
placement landmine respected (public hooks, absent from `ADMIN_HOOKS`); `remember_me`
threading; rate limit before lookup; tests that pin real behavior. Three findings, two
fixed and one documented.

## Findings

### 1. BUG - MEDIUM — the guide told LiveView hosts to pass `scope:`, but `for_page/2` silently ignored it whenever `socket:` was given (fixed)
- **Where:** `lib/phoenix_kit/sign_in_options.ex` (`signed_in?/2`, `module_methods/3`),
  `lib/phoenix_kit/sign_in_method.ex` (`for_socket/2`), `guides/sign-in-on-your-own-page.md`
- **Problem:** the guide's LiveView bullet said a signed-in visitor gets nothing "with an
  authenticated scope on the socket **(or in `scope:`)**", but `signed_in?/2` read
  `opts[:scope]` only in the `nil ->` arm — with a socket present,
  `assigns[:phoenix_kit_current_scope]` was the only source, and `module_methods/3`'s
  socket clause ignored `opts` entirely. A host page outside the kit's `live_session`s has
  no scope assign (the guide never mentions the on_mount hook that would add one), so a
  developer following the guide added `scope:` next to `socket:`, believed the guard was
  active, and it was not: a signed-in visitor was offered the block, and one click ran
  `log_in_user` → `MultiSession.forget_persisted_accounts()` — the exact harm the guard
  exists to prevent. Module `:visible` checks also received `scope: nil`.
- **Fix applied:** the code now honors the guide — `current_scope/2` falls back to
  `opts[:scope]` when the socket has no scope assign (the assign wins when both are
  present), and `SignInMethod.for_socket/3` takes an optional scope that wins over the
  assign, so the `:visible` checks receive it too. The `@doc` and the guide now state the
  fallback explicitly. No in-repo caller passed both, so no existing behavior changes.
- **Tests:** `sign_in_options_test.exs` ("a scope: next to socket: reaches the guard and
  the visibility checks") — authenticated `scope:` with a bare socket offers nothing; an
  anonymous one reaches a scope-bound `:visible` check; no `scope:` changes nothing.

### 2. NITPICK — the one-time passkey finish token was logged in full (fixed)
- **Where:** `lib/phoenix_kit/api/oauth/request_log.ex` (the filter `RequestTimer` logs
  through), pre-existing and already filed in this PR's `CLAUDE_REVIEW.md`
- **Problem:** `redact/1` hid only `/oauth/consent/` and `/handoff/` tokens and dropped
  `/oauth/` queries; `/users/passkey/finish/<token>` was written verbatim (START at
  `:debug` before the token is spent, END at `:info` after). Unlike a consent or handoff
  token, a sign-in finish token redeems on its own, from any browser, until spent — so it
  must not sit in a log. #1113 puts the button on every host page, so these URLs now
  originate from more pages. The QR-login finish URL has the same shape.
- **Fix applied:** `RequestLog` now filters the token of `/passkey/finish/` and
  `/qr-login/finish/` paths in the request line, in plain text messages, in other
  chardata, and in `path/1`; the query (a `return_to`) is kept. The moduledoc states why
  these tokens are filtered rather than relied on to be useless.
- **Tests:** `request_log_test.exs` gains "the sign-in finish paths" describe (both
  kinds, with and without a prefix, query kept, plain text, chardata, `path/1`, and a
  path that only mentions a finish left as it is).

### 3. NITPICK — `own_host?/1` fails open when the socket has no host URI (documented, not changed)
- **Where:** `lib/phoenix_kit/sign_in_options.ex` (`own_host?/1`),
  `guides/sign-in-on-your-own-page.md`
- **Problem:** `own_host?(_socket), do: true` catches `host_uri: nil`, `%URI{host: nil}`
  and `:not_mounted_at_router`, so on the connected mount of a root `live_render` (no
  router) the passkey button is offered on any host and can only fail in the browser.
  Display-only: the ceremony is pinned server-side (`Passkeys.check_relying_party/1`)
  and by the browser's rpId-vs-origin rule, so there is no security impact.
- **Why not changed:** the fail-open is pinned by the PR's own test ("passkey needs the
  switch and a LiveView socket" asserts `passkey?` on a bare `%Phoenix.LiveView.Socket{}`),
  and fail-closed would silently drop the button on every mount that does not carry a
  host URI. The guide now documents the exception instead: a socket that knows no host is
  offered the button, and there it can only fail, never sign in on the wrong host.
