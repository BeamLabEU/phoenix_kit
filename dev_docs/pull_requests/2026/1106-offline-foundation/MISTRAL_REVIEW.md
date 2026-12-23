# PR #1106 — Add opt-in offline groundwork: connection status, an unsent-work guard and a per-person browser outbox

**Author:** mdon · **State:** merged at `7ab44670e` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the already-fixed items are verified holding (entry-cap race — `put` counts
and writes inside one `backend.partition` transaction; Safari renewal — `mark()` on every
write and on reads finding entries; `stamp_identity` wired through
`Integration.call(conn, :phoenix_kit_auto_setup)`; the multi-account logout door exists).
The findings below are **recorded, not fixed**: they sit in a deliberate fail-closed
security handshake whose parts interact, and changing either half alone can open the
"write for the person who left" hole the guard exists to close. They need the PR owner's
design decision and a real-browser run, not a review-time patch.

## Findings (recorded, not fixed)

### 1. BUG - MEDIUM — a tab whose `pk_offline_used` cookie vanishes *without* a logout is locked out of its own outbox until reload
- **Where:** `priv/static/assets/phoenix_kit.js` (`refusal()`, the outbox `guard()`)
- `usedValue` is captured once at load and re-assigned only by `mark()`/`wipe()`; every
  outbox op runs `guard()` → `refusal()` **before** `mark()`. Once the cookie is gone or
  re-created by another tab, `cur !== usedValue` answers `signed_out` for writes **and
  reads**, and the tab can never re-mark. Cookie loss without logout is realistic:
  Safari's 7-day script-cookie cap (the follow-up's renew-on-every-write is unreachable
  once refused) hits an idle long-lived tab; eviction does too. A still-signed-in
  person's tab silently loses offline capture and access to its own unsent entries, with
  a wrong failure reason.
- **Why not changed here:** logout is detected by the wipe markers *and* by the used
  cookie's disappearance; the server drops the used cookie at logout only inside
  `after_logout/1`'s condition (finding 2). Distinguishing "cookie lost" from "person
  left" safely means deciding what proves the person is still signed in — a design
  decision for the owner, to be verified in a real browser.

### 2. NITPICK — `after_logout/1`'s doc says `available?/0`, the code checks `enabled?()`
- **Where:** `lib/phoenix_kit/offline.ex`
- They differ only while the setting is unsaved (`enabled?` defaults to the annotations
  config, `available?` to the foundation config). On a foundation-only config site with a
  capped used-cookie, logout sets no wipe cookie although the outbox part is on. The doc
  also promises "turning offline mode off later still wipes what was stored while it was
  on". Interacts with finding 1: the condition is part of what makes a cookie-less logout
  detectable.

### 3. NITPICK (by design, premise breaks with several accounts) — one account's logout wipes every account's outbox
- **Where:** `lib/phoenix_kit_web/users/session.ex`, `phoenix_kit.js` (the wipe)
- Logging out one account of several calls `Offline.after_logout()` → person-less wipe
  cookie → next boot deletes the **whole** database, including the still-signed-in root
  account's unsent entries; the logout question counts every person's entries (marked
  intentional). The guide documents "a logout takes it all" premised on "everything a
  device keeps is the signed-in person's" — false when two accounts share the browser.

### 4. NITPICK (effectively dead code) — `beforeLogout` fails open
- **Where:** `priv/static/assets/phoenix_kit.js`
- `if (!confirmApi || typeof confirmApi.ask !== "function") return true;` proceeds to the
  wipe without asking. `PhoenixKitConfirm` is defined earlier in the same bundle, so this
  fires only if that section failed to run.
