# PR #1078 — organization membership writes (Vibe review of the merged state)

Reviewed the merged PR #1078 (`042cc0712` plus the follow-up `5694657b0`) and the
adjacent recent commits (`9613c2942`, `76d3ca8d9`, `4ef2bc20f`, `ddb038645`,
`3b5a82d3c`, `2926e9bb0`, `4393fedf3`) against `main` at review time.

## What I verified in the final state

- The four CODEX findings are fixed in `5694657b0`:
  - the invite-only admission mark is written inside the acceptance transaction
    (`do_accept_invitation/4` runs `admitted_user/1` under lock and commits it with
    the acceptance), so a withdrawn invitation can no longer leave the person
    admitted;
  - decline and the trusted cancel decide under `FOR UPDATE` on the invitation row;
  - creation binds the recorded inviter to the authorizing session
    (`authority.person_uuid != inviter.uuid` rolls back) inside one transaction
    that locks the organization and the actor, with the mail sent after commit;
  - `add_member` resolves the target from the server-side `available_members`
    list, so a forged uuid changes nothing.
- Lock-order audit across all membership writers: the organization row is always
  locked before person rows (create: org -> actor `FOR KEY SHARE`; accept: person
  advisory -> org -> invitee -> invitation `FOR UPDATE`; `change_older_tie`:
  advisory -> org -> person -> actor `FOR KEY SHARE`; the manager-invitation paths
  match). No inversion found; `member_invitation_concurrency_test.exs` covers both
  commit orders for cancel and decline against real connections.
- Fails closed on a nil actor: an explicit `actor: nil` is `{:ok, nil}`, which
  `Actor.admin/1` refuses — only the absent key (`:error`) takes the unchecked
  system path. Pinned by "refuses a users-permission holder and an explicit nil".
- The new gettext msgids are in `default.pot` and all ten `.po` files, translated.
- The adjacent cron/sitemap/sortable fixes hold up: `switched_off/2`'s `catch`
  clause handles the `confirm_read!/2` throws (nothing marked on an unreadable
  confirm); the XSL href escapes braces before XML-escaping; the SortableJS retry
  skips hooks destroyed meanwhile.

## Findings

- **IMPROVEMENT - MEDIUM (fixed here):** the `cancel_invitation` event in
  `user_form.ex` mapped `{:error, :forbidden}` to the generic "Failed to cancel
  invitation", while `add_member`, `invite_member` and `remove_member` all answer
  with the specific "Only an Owner or Admin can change a person's organizations."
  The handler now maps `:forbidden` to `deny_membership_action/1` like the rest;
  two new tests in `membership_authority_test.exs` pin a refused
  users-permission holder (invitation stays pending, flash says why) and the
  Admin success path.
- **ENVIRONMENTAL (not a code bug):** `registration_test.exs`'s `get_first_user/0`
  and `get_first_user_uuid/0` failed because the shared test database held stale
  committed users (`apikeys_*`, `manager-*`) leaked by earlier runs that used
  `Sandbox` `:auto` mode. The rows were deleted; the file passes 31/31. On a shared
  server, run the suite against a clean database (`mix test.reset`) or a scratch
  one (`PGDATABASE=... mix test`).
- **NOTE (accepted, deliberately not changed):** member acceptance re-checks the
  inviter's Owner/Admin role inside its transaction but does not lock the inviter
  row, so a demotion committing between the check and the acceptance is not
  blocked. The window is the transaction itself, and the invitation was issued by
  a verified Owner/Admin under lock at creation; locking the inviter row as well
  would need a single sorted `Locks.users!/2` call to keep the lock order. Left as
  documented ("on the row as it is now").
- **PRE-EXISTING, out of scope:** 13 failures in `test/phoenix_kit/` (OAuth client
  resolution/grants key naming, `FileHashTest` chunk timeout) reproduce in
  isolation and the reviewed commit range touches no file under
  `lib/phoenix_kit/api/` or `file_hash.ex` — environmental (shared Postgres under
  load), not a regression from these changes.

## Verification

- `mix precommit` passed after the fix: compile `--warnings-as-errors`,
  `deps.unlock --check-unused`, `test.compile`, `quality.ci` (format, credo
  `--strict`, dialyzer), 1067 JS tests.
- Targeted: the 75 invitation/membership/concurrency tests pass; 744
  sitemap/install/oban tests pass; `membership_authority_test.exs` 22/22 including
  the two new cancel tests; the full `test/integration/users/` +
  `test/phoenix_kit_web/users/` half passes 1444/1444; `registration_test.exs`
  31/31 after the stale-row cleanup.
