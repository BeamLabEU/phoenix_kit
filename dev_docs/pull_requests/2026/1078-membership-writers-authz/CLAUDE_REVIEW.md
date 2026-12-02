# PR #1078 — organization membership writes (Claude review)

**Author:** timujinne · **Merged:** 2026-12-01 (`ba61e6646`, with the Codex follow-up
`5694657b0` and the Vibe follow-up `bcc302517`) · **Reviewed:** the state on `main` at
`01df96dcd`.

The Codex and Vibe reviews in this directory were read first; their fixes were re-checked
against the code and hold.

## Verdict

Sound. The membership writers are authorized in the context, under locks, from the session's
`Actor`; nothing found lets a `users`-permission holder write a tie. One user-facing finding,
fixed here.

## What was checked

- **Every writer of `users.organization_uuid`.** `Auth.set_organization/3`,
  `remove_from_organization/2`, `change_account_type/3`, `PersonOrganizations.attach/4`,
  `detach/4`, `remove_member/3` and member acceptance. With `actor:` each ends in
  `Actor.admin/1` inside the transaction that writes; an explicit `actor: nil` is refused
  (`Keyword.fetch/2`, not `get`). `put_organization/2` / `clear_organization/1` are the only
  unchecked writers and are `@doc false`, called from inside those transactions only.
- **The callers.** `user_form.ex` and `user_details.ex` pass `manager_actor` on every event and
  resolve the person from server-side lists (`available_members`, `organization_members`), so a
  forged uuid names nobody. `update_account_type_fields/3` reads `socket.assigns[:manager_actor]`,
  which fails closed.
- **Acceptance.** `do_accept_invitation/4` judges on rows read under lock (person advisory →
  organization → invitee → invitation `FOR UPDATE`), the admission mark is written in the same
  transaction, the invitee has to be an active person acting as themselves, and the address has
  to be proven (`address_proven?/3`; the manager path uses the same function now).
- **The token path.** Registration stores `pending_invitation_uuid` only when the invitation is
  for the address just registered (`invitation_for?/2`), and `token_of?/2` compares the page's
  token with that invitation's own hash in constant time, so a token of another invitation
  proves nothing.
- **Lock order** create (organization → actor `FOR KEY SHARE`), cancel (same), accept and
  decline (person advisory → organization → person → invitation): no inversion.
- **Other repos.** No sibling module or host in the workspace calls
  `Invitations.create_invitation/4` for a member or the `Auth` setters; the only hits are
  vendored copies of older cores.

## Findings

- **IMPROVEMENT - MEDIUM (fixed).** The PR added refusals that no retry can change — the
  inviter is no longer an Owner or Admin (`:invitation_not_authorized`), the organization takes
  no members any more (`:organization_not_active`, `:organization_managed`,
  `:organization_not_found`) — and the banner's Accept answered all of them, like a withdrawn
  invitation (`:not_pending`), with "Failed to accept invitation. Please try again." The person
  is sent round in a circle while the banner keeps offering the invitation.
  `InvitationHook.accept_error_message/1` now answers these (and the manager path's
  `:organization_not_active_managed`, `:relationship_type_archived`) with "This invitation is no
  longer valid."; `:expired` and `:unconfirmed` keep their wording, everything else stays
  generic. An unknown uuid (`:not_found`) is deliberately left generic: the page never offers
  one. New msgid in `default.pot` and the ten `.po` files;
  `test/phoenix_kit_web/hooks/invitation_hook_messages_test.exs`.

## Not changed, on record

- **NITPICK.** The banner (`list_pending_for_email/1`) still lists an invitation whose
  acceptance is bound to be refused (inviter demoted, organization switched off). It can be
  declined, and the message now says why Accept does nothing. Filtering the list would cost a
  role read per invitation on every mount.
- **Behaviour change for hosts (CHANGELOG at release).** `create_invitation/4` for a member now
  requires the inviting `%User{}` to be an active Owner or Admin even without `actor:`, and
  acceptance re-checks it. A host that invited in the name of the organization account, or of a
  person who is neither, gets `{:error, :forbidden}`.
- **NOTE.** The inviter's role is read, not locked, at acceptance (Vibe's note); agreed that
  the window is the transaction itself.
- **NOTE.** With `require_email_confirmation` off, an unconfirmed account older than the
  invitation is accepted as holding the address. That is the installation's own policy
  (nothing proves addresses there) and is stated in the moduledoc.

## Verification

`mix precommit` green (compile with warnings as errors, format, credo `--strict`, dialyzer,
1100 JS tests). `mix test` over `test/integration/phoenix_kit_web/components`,
`test/phoenix_kit_web/components/core`, `test/phoenix_kit_web/hooks`, `test/integration/users`
and `membership_authority_test.exs` on a real database: 10 doctests, 2765 tests, 0 failures.
The full suite was not run. The same run covers the fixes recorded in the #1079 and #1080
reviews.
