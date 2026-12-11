# PR #1106 — Opt-in offline groundwork: connection status, an unsent-work guard and a per-person browser outbox

**Author:** mdon · **State:** open, merged locally as `7ab44670e` (PR head `a825d1feb`, 6 commits) · **Reviewed:** 2026-12-11 onto `main` with #1105

**Verdict:** sound, and careful where it matters (whose data, who may read it back, what a logout
leaves behind). One gap in the logout wipe on Safari is fixed on top.

**Run on the merged tree with the follow-up:** `mix precommit` passes (1549 JS tests). On a scratch database the unit, web, module, users and
i18n suites: 16143 tests, 4 failures. One was the admin-layout snapshot, updated for the theme
fix; the other three were two 60 s timeouts and a cancelled query on a loaded machine, and all
pass run alone.

## What was checked and holds

- **Off means off.** The outbox needs the config switch and a marker on the page; core renders
  none. The wipe at logout runs whatever the switch says, and does nothing for a browser that never
  wrote.
- **The logout doors.** `log_out_user/1` and the logout of one account of several both call
  `after_logout/1`. A revoked or expired session wipes nothing; the guide says so.
- **Cookies.** The server's cookie and the script's deletion agree on the path, and the server's
  flags do not stop the script from deleting it behind a TLS-terminating proxy.
- **Partitions.** Person and namespace are joined with a separator a namespace may not contain.
  A stale tab is refused through the mark's value and its writer's tag.
- **The connection reading** matches LiveView 1.2's classes: `displayError` clears the connected
  class, a live navigation passes through `phx-loading` without reading as a loss.
- **The guard** holds elements, not ids: one that left the page no longer holds it, and the
  `beforeunload` listener exists only while something is marked.
- **`owner_matches?/2`** refuses another account, an anonymous entry sent by a signed-in person, and
  anything that is not a string.

## Findings

### IMPROVEMENT - MEDIUM — On Safari a logout could leave the outbox behind (fixed)

A logout wipes the outbox only when the browser sends `pk_offline_used`, which the script sets on
the first write with a one-year `max-age`. Safari keeps a cookie set by a script for seven days at
most. Someone who wrote once and logged out on day eight left their entries on the device.

The cookie is now renewed by every write, and set again when a read finds entries and the cookie
is gone. A page that had the mark and lost it is still refused as before (a logout and an expiry
look the same from there); a reload clears that. Test in `offline.test.cjs`. Someone who neither
writes nor opens a page that reads the outbox for seven days and then logs out is still not
covered; closing that needs the server to set the cookie.

### NITPICK — A tab opened before anything was written can write after a logout elsewhere (not fixed)

With no mark seen at load and none present now, the tab cannot tell "nothing was ever written"
from "written and wiped". It writes to its own person's partition, so nobody reads another's data;
the entries stay until the next logout. The guide covers the case where another person wrote
since, not this one.

### NITPICK — Two writes at once can pass the entry cap by one (not fixed)

`put` counts, then writes, in separate transactions. The cap is a guard against runaway growth, so
one over is harmless.

### NITPICK — "No new listener" is not quite so (not fixed)

Every page gets the `input`/`beforeinput` capture listeners, opted in or not; they return after one
`closest()`.
