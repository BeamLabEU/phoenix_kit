# PR #1104 — Tell the integration watchers when a connection stops working

**Author:** timujinne · **State:** open, merged locally as `276bcd847` (PR head `fa228f9f6`, two commits) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** right in its hard parts: the once-per-breakage claim under the connection lock, the
rotated-token race, giving the claim back when nobody was told, and never failing the refresh
path. One gap in who is told is fixed on top. One design gap that needs a new feature of the
notification types is recorded but not fixed.

**Run on the merged tree with the follow-up:** `mix precommit` passes. On a scratch database,
the integrations, notifications, users and settings suites: 3665 tests, 0 failures (the PR's
own 66 tests included).

## What was checked and holds

- **Only website connections.** `refresh_access_token/1`, `authenticated_request/4` (through
  `get_credentials/1`) and `claim_alert/2` all resolve with the default `:system` owner. A
  user's personal OAuth connection never reaches the watchers, so the site's Owners are not
  told about someone's private account.
- **The claim.** It runs under `ConnectionLock.run/2`. It requires `status == "error"`,
  `auth_type == "oauth2"`, `untold?/1`, and that the stored refresh token is still the one the
  refused attempt sent; then it stamps `alert_sent_at`. A concurrent refresh that saved a new
  token first makes the loser silent. The other order may tell once, as the PR says.
  Notifications switched off means no claim. Nobody told (`notify_broken/3` returning 0) gives
  the stamp back, but only if it is still that stamp.
- **Cleared on recovery.** A successful refresh, a successful Test (`record_validation/3` with
  `:ok` or `{:ok, _}`), connecting again and disconnecting each drop `alert_sent_at`.
- **Never raises on the refresh path.** `notify_broken/3` and each watcher's telling are guarded
  one by one (rescue plus catch, so an exit from a dead pool is covered). The log carries the
  failure's class only, never the connection's name or the person's address.
- **Delivery.** `Notifications.create/1` is the standalone entry point, which checks the kill
  switch and the recipient's preference for the type. With a type set, it routes to the
  external channels the watcher ticked for `integrations`. That is not a direct row insert.
- **A deleted user.** `Auth.delete_user` takes them off the list after the delete's transaction,
  under the setting's row lock. A uuid left behind matches nobody and is skipped.
- **The settings form.** It accepts only candidates read at the moment of the event, not at
  mount. The hidden empty value lets "nobody" be saved. The form has an id.

## Findings

### IMPROVEMENT - MEDIUM — A watcher who lost the right to manage integrations was still told (fixed)

Candidates are the active Owners and holders of `integrations_system`, "who can open the
connection the notice links to". But `recipients/0` filtered the chosen list by `is_active` only.
Someone chosen while an admin, whose role later lost `integrations_system`, kept getting a notice
that names the connection and links to a page they cannot open. Meanwhile the Owners, who
could act on it, were not told.

**Fix:** a new `Watchers.chosen_recipients/0` keeps only chosen people who are active and still
an Owner or a holder of `integrations_system`. `recipients/0` falls back to the Owners when none
qualifies. `Permissions.users_with_permission/1` answers `[]` on a database error, which fails
toward the Owners. The settings page's "none of the chosen people is active" notice now asks
`chosen_recipients/0`, so it agrees with who is actually told.

The watcher tests chose plain users, so they now choose Admins holding `integrations_system`
(`watcher/0`). A new test covers a chosen person with no rights: the Owners are told, not them.

Not changed: the notice's wording still says "is active" for the lost-permission case, which is
slightly imprecise. A new msgid would need nine translations for a rare case.

### BUG - MEDIUM — Two "one telling fails" tests break once #1103 is in (fixed)

"the others when telling one of them fails" and "only those who were told are counted" made one
telling fail with a module channel whose `configured?/2` exits. On this PR's own branch that
exit escaped `Notifications.create/1`, because routing asked `channel.configured?/2` directly.
#1103, merged just before, routes a module's channel through `Channels.target?/3`, which
survives the exit, so every watcher was told. On the merged tree both tests fail with `[1, 1, 1]`
and `3`. The code under test is right; only the trigger stopped working.

**Fix:** `DeadChannel.key/0` exits once when armed. The channel registry rescues a raise in
`key/0` but not an exit, and the first registry walk after arming happens inside the first
watcher's `create/1`, before its row is written. `first_telling_fails/1` registers the module
(now with `enabled?/0`, as a real module has) and arms it. Both tests pass again and still prove
one telling failed (`[0, 1, 1]`, `2`, and the single "a watcher could not be told" warning).

### IMPROVEMENT - MEDIUM — Every user sees "Connections stopped working" in their notification settings (not fixed)

`integrations` is a core type, and `Types.shown/0` has no way to show a type to some viewers
only. So a plain user's notification settings now list a kind of notification they can never
get. Turning it off does nothing for them, and leaving it on does nothing either. The same holds
for any future admin-only type. A proper fix is a per-type audience in `Types` (say,
`shown_to: {Mod, :fun}` asked with the viewer's scope by the settings matrix and the Messages
page), which is a feature of its own. Left as a follow-up.

### NITPICK — `assign_watchers/1` reads the database in `mount/3`

`Watchers.candidates/0` and `chosen/0` run on both renders. The page already loads its
connections and the encryption report in `mount/3`, so this follows the page's existing shape
rather than adding a new pattern. Moving the whole page's loading to `handle_params` is a
separate cleanup.

### NITPICK — The notice's link is stored as a real path

`Routes.path("/admin/settings/integrations/<uuid>", locale: …)` stores the configured admin
segment and locale in the notification row. If an install later renames `admin_path`, old
notices link to the old segment. Other standalone notifications store their links the same way,
so this is a property of the notification links in general, not of this PR.
