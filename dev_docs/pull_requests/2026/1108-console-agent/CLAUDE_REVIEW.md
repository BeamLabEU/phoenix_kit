# PR #1108 — Add PhoenixKit Console: the site side (linking, signed check-ins, shared items, live view)

**Author:** mdon · **State:** open, merged locally onto `main` (PR head `48487b09b`, 18 commits) · **Reviewed:** 2026-12-14

**Verdict:** sound. The protocol is careful where it counts: the single-use linking state is bound
to the admin who started it, every request is signed over method, host, path, ids, time, nonce and
body hash, the wake endpoint answers a stranger nothing and does nothing before the cheap checks,
and both leases (check-in and live socket) are taken and released in one conditional statement
each. Two bugs are fixed on top: one stopped wake-up calls working on multilingual sites, the other
made Resume wait for the old job.

**Run on the merged tree with the follow-up:** `mix precommit` passes (credo, dialyzer, 1568 JS
tests). The full suite on a scratch database, which built the chain through V240: 102 doctests,
19362 tests, 0 failures, 34 skipped, 1 excluded (`:requires_createrole`). The three new tests fail
without the fixes.

## What was checked and holds

- **Linking.** `complete_linking/4` finds the enrolment by the state's hash, refuses another
  admin's (`:other_user`) and an expired one, and clears the state in a conditional `UPDATE` before
  the exchange, so two concurrent callbacks cannot both exchange. The console's ids are held to
  `[A-Za-z0-9_-]{1,64}` before they reach headers and the signed text. The admin compares both
  fingerprints before the first check-in.
- **The envelope.** `Envelope.verify/5` rebuilds the canonical string from what the receiver saw
  (its host, `request_path`, the bytes it read), rejects a repeated header instead of reading it as
  absent, compares the key id in constant time and checks the timestamp window. Bodies travel as
  `application/octet-stream`, so the host's `Plug.Parsers` passes them through unhashed.
- **The wake endpoint.** Rate-limited per client network before anything else, the type, time and
  nonce length checked before the link lookup, the nonce single use per node, and the same `202`
  for every outcome. It only makes the site connect early to its own console. The per-node nonce
  window is documented in the PR as accepted.
- **Check-in scheduling.** One unique job per link (executing excluded, so a job can insert its
  successor), a row lease taken in one `UPDATE … WHERE lease expired AND due`, released only when
  the row still holds this run's `lease_until`. The watchdog re-checks its condition in the write
  and leaves a running lease alone. `max_attempts: 1` with the back-off on the row is right for a
  self-rescheduling job.
- **The chain token.** `chain_next` is committed before sending and only where none is committed,
  so a retry resends the same pair and two runs cannot send two successors. The ack is written only
  while the committed token is still the one sent.
- **The live socket.** The lease and fence move together (`take_lease`, `renew_lease`,
  `bump_fence`, `release_lease`, all conditional on owner and fence), each reconnect signs afresh
  with a new fence, a reconnect sleep (10 s at most) stays under the 20 s lease, and a hung
  collector is killed and its late answer ignored. Answers are checked for size and encodability
  before they reach `Jason.encode!/1`, and error reasons reaching `to_string/1` are atoms.
- **Items.** Off by default, only declared keys can be switched on, a tombstone stays queued until
  a check-in carrying it is acknowledged, a module's items must start with its own key, and a
  collector that raises, hangs or returns a value its kind cannot encode fails its own item only.
- **Key rotation** sweeps the links' private keys with the other three sources, in the same
  transaction, under row locks.
- **House rules.** `Link` uses `PhoenixKit.SchemaPrefix`; V240 is prefix-safe (bare index names,
  qualified function call, no extension or schema creation); the table is in
  `ModuleOwnedTables`' core list; the watchdog cron is in all three places of `oban_config.ex` and
  in `config/config.exs`; the page is behind `settings.security` in the static map, the tab and
  `SecurityGate` (mount and every event); its one `phx-change` form has an id; no inline handlers;
  Forget uses `confirm_attrs/2`.

## Findings

### BUG - MEDIUM — The wake path carried a locale segment on a multilingual site (fixed)

A check-in reports `capabilities.wake_path`, the path the console posts its wake-up call to. It
was built with `Routes.path("/console/wake")`, which takes a locale segment from the process's
Gettext locale whenever the site is multilingual and that locale is not served prefixless. The
wake route is mounted under the URL prefix only (`PhoenixKitWeb.Integration`, no `:locale` scope),
and `/console` is not one of `Routes`' reserved paths, so:

- on a multilingual site whose primary language keeps its prefix (`default_language_no_prefix`
  off, the default), every check-in from the Oban job reported `/phoenix_kit/en/console/wake`;
- an admin pressing **Check in now** or **Confirm and link** on a page in Estonian reported
  `/phoenix_kit/et/console/wake`.

Either way the console's wake-up calls got a 404, live view only came through the slower
`go_live` fallback, and the console would suggest "Always stay connected" for a site that does
answer wake-up calls. The path is now built with `locale: :none` (`CheckIn.wake_path/0`). Test:
`test/phoenix_kit/console_agent/wake_path_test.exs` (multilingual settings, both cases).

### BUG - MEDIUM — Resume waited for the old job (fixed)

`CheckInWorker.schedule/1` inserts the link's job, unique on the link across `available`,
`scheduled` and `retryable`. Pausing a link leaves its waiting job in place (it finds the link
paused when it runs and stops). Resuming before that job's time set `next_due_at` to now and
called `schedule/1`, which hit the unique conflict and returned the old job: the first check-in
after Resume waited until the old time (up to the console's delay, at most an hour), while the
page said "Check-ins resumed" and showed the next check-in as now. "Check in now" had the same
shape (the waiting job stayed at its old time and ran once for nothing).

`schedule/1` now always passes an explicit time and `replace: [scheduled: [:scheduled_at]]`, so a
waiting job follows the row, which is what the moduledoc already said ("the link row is the
schedule"). Test: "resuming moves the link's waiting job to now, not to its old time" in
`test/integration/console_agent_test.exs`.

### IMPROVEMENT - MEDIUM — The Console page's strings are not in the catalogue (not fixed)

The PR adds about 70 msgids (`lib/phoenix_kit_web/live/settings/console.ex`, and the tab label)
and touches no file under `priv/gettext/`. The page renders English in all nine languages, and
`mix gettext.extract --check-up-to-date` fails. (It also fails on `main` before the merge, for
about ten strings of the permissions-matrix and API commits.) Earlier PRs shipped their
translations. Not done here: it means adding the entries to `default.pot` and translating them
in the nine `.po` files, then checking that the round-trip leaves no fuzzy entries (fuzzy entries
are served).

### IMPROVEMENT - MEDIUM — The console address is not checked against internal addresses (not fixed)

The admin's console URL goes through `normalize_console_url/1` only: https anywhere, plain http
for loopback. The site then posts to fixed paths there (`/console/api/v1/link/exchange`, check-ins,
unlink) and shows the HTTP status of a failed exchange on the page. Someone holding
`settings.security` can therefore make the server send POSTs to internal https services and learn
whether a host and port answer. The paths are fixed and the reply is not shown, and the holder is
already a trusted admin, so this is not fixed here. If it is tightened, the house guard is
`Storage.Endpoint.check/3` with `:system` (it allows loopback, which the development console
needs), at linking and at each check-in.

### NITPICK — Cancel on "Waiting for you" does not tell the console (not fixed)

`forget/2` notifies the console only for an `active` or `paused` link. A link cancelled at the
confirmation step has `console_link_id` set, but the console is not told and keeps a pending link
until its own expiry. Harmless (no check-in ever comes), so left to the console.

### NITPICK — A link deleted mid-action raises instead of answering (not fixed)

`confirm_linking/2` matches `{:ok, link} = … repo().update()` and `Items.update_settings/2` uses
`repo.one!`. If another admin forgets the link between the page's re-read (`with_link/2`) and the
write, the first raises `Ecto.StaleEntryError` and the second `Ecto.NoResultsError` (also reached
from `after_ack/3` in a check-in). The LiveView crashes and remounts showing the current state, and
a job ends failed. A narrow race with a harmless outcome.

### NITPICK — Two buttons run a check-in inside the LiveView (not fixed)

**Check in now** and **Confirm and link** call the check-in synchronously: up to 15 s of collecting
and a request cut off at 20 s, during which the page does not respond. Fine for a button that says
what it does; `start_async/3` would keep the page responsive if it becomes a complaint.

### NITPICK — `ModuleOwnedTables` order (fixed)

The new core table was listed after `phoenix_kit_handoff_tokens`; the list is otherwise
alphabetical. Moved after `phoenix_kit_buckets`.
