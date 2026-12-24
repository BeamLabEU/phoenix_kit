# Proof of the email address

`confirmed_at` does not say that the holder of an account proved its address: an
administrator can set it. A module that hands something over on the strength of
an address (attaching earlier guest orders to an account, say) asks for the proof
instead.

```elixir
alias PhoenixKit.Users.Auth

Auth.email_proven?(user)                                   # the current address
Auth.email_proven?(user, methods: ["magic_link", "oauth"]) # only these
Auth.email_proven?(user, after: cutoff)                    # and only since then
Auth.email_proof(user)  # %{email: …, method: …, at: …, exclusive: …} | nil
```

A module that must run on an older core asks
`function_exported?(PhoenixKit.Users.Auth, :email_proven?, 2)` (after
`Code.ensure_loaded?/1`) and treats "no function" as "not proven".

## What `email_proven?/2` answers

It is true when all of these hold:

1. the account is confirmed;
2. the stored proof names the account's current address;
3. its method is accepted (every method but `"email_link"`, unless `:methods`
   says otherwise);
4. the proof is **exclusive**, unless the call says `exclusive: false`.

Any other option raises, so a misspelled one cannot widen what is accepted.
`:after` and `:before` are strict, and proof times are cut to the second.

## Exclusive: who else can sign in

Anyone can register an account with someone else's address and a password of
their own. If that account is later confirmed, by the emailed link or by an
administrator, the password stays. When the holder of the address then signs in
with a magic link, they have proven the address, and the stranger can still sign
in. Attaching the holder's orders to that account would show them to both.

So a proof carries `exclusive`: true only when nobody but the holder had a way
into the account once the act was done.

| Act | Method | Exclusive |
|---|---|---|
| magic link, OAuth or external proof on an **unconfirmed** account | `"magic_link"`, `"oauth"`, `"external_proof"` | yes: every way in is ended first |
| `confirm_user_from_external_proof(user, reset_credentials: true)` | as given | yes: every way in is ended first |
| magic-link registration | `"magic_link_registration"` | yes: the holder made the account |
| new account through OAuth, address asserted by the provider | `"oauth"` | yes |
| mailed password reset | `"password_reset"` | when it leaves no passkey, linked provider account, API key, connection or module's way in |
| any later proof on a confirmed account | as above, or `"email_change"`, `"email_link"` | only if the account's proof already was |

"Ending every way in" removes the password, sessions and other tokens, passkeys,
linked provider accounts, a linked chat, personal API keys and OAuth connections,
whatever `api_pw_change_revokes` says. A key made on Settings -> API in the
account's own name is not ended (it may be an integration's): while one is live,
the proof is written without the mark. The ways in that modules hold are ended too
(below, "A module that signs people in"). When a confirmation or reset removes
passkeys, linked accounts or a module's ways in, the activity feed gets
`user.credentials_ended` with the counts.

Two removals can surprise a person who did nothing wrong, both on the first
magic-link or OAuth confirmation of an **unconfirmed** account:

- a provider account linked at sign-up, when the provider did not vouch for the
  address, is removed by the first magic link: nothing shows that the address's
  holder made that link. They can link it again;
- with `require_email_confirmation` off, an unconfirmed account is a working
  account, and passkeys added to it go with this confirmation. The person adds
  them again.

## A module that signs people in

A module that keeps something of its own that signs a person in (an eID identity, a
device token) implements `c:PhoenixKit.Module.sign_in_credentials/2`:

```elixir
def sign_in_credentials(user_uuid, :count), do: MyModule.Identities.count(user_uuid)

def sign_in_credentials(user_uuid, :end) do
  {ended, _} = MyModule.Identities.delete_all(user_uuid)
  ended
end
```

Each call runs in a task of its own, with its own database connection and a
2000 ms deadline, while the sign-in waits: quick database work only, no network
calls. Several modules are counted at the same time and ended one after
another. `:count` is also asked ahead of a reset
(`reset_credentials_blockers/1`), so it must change nothing. After the commit
core counts once more, so a credential added while the rotation ran takes the
mark back — **unless the caller holds a transaction of its own** (the OAuth
confirmation of an existing unconfirmed account does): inside one the recount
is skipped, so a module credential re-added between the pre-transaction count
and the outer commit keeps the mark. A host that gates a handover on
`email_proven?/2` in such a flow counts once more itself, after the commit.
Core asks every registered module, enabled or
not, so answer `0` when the module has no tables yet. A module that raises,
misses the deadline or answers anything but a count costs the account its mark,
not its sign-in.

Inside a caller's transaction (the OAuth confirmation of an existing unconfirmed
account is one) the hook needs a second connection from the pool. **Under the
Ecto SQL sandbox it has none**: a query there waits for the test's connection and
misses the deadline, so the test sees a slow sign-in and no mark (or, asked
ahead of a reset, `:module_sign_in_unknown`). Test the callback by calling it,
and core's use of it outside a transaction.

A module that has such a credential and does
not implement the callback makes `email_proven?/1` answer true while the
credential still works.

### An account that is not proven

With no backfill, and for any password account confirmed by the emailed link or
by an administrator, `email_proven?/1` is false. Two things change that:

- the person resets their password through the mailed link;
- the application calls `confirm_user_from_external_proof/2` with
  `reset_credentials: true`, after the person has just proven the address and
  has agreed to be signed out everywhere and to lose their password, passkeys,
  linked accounts, personal keys and connections.

The reset costs the person all of that whether or not it ends with the mark, so
ask first what would keep it from doing so, and do not offer a reset that cannot
help:

```elixir
Auth.reset_credentials_blockers(user)
# => [] | [:settings_api_key] | [:module_sign_in_unknown] | both
#    | [:no_account] | [:api_only_account] | [:managed_organization] | [:email_changed]
```

| Blocker | Meaning |
|---|---|
| `:settings_api_key` | a live key made on Settings -> API in the account's name, which the reset keeps. An administrator revokes it there |
| `:module_sign_in_unknown` | a module that signs people in did not answer how many ways in it holds |
| `:api_only_account`, `:managed_organization` | such an account is never proven |
| `:email_changed` | the row has another address than `user` |
| `:no_account` | the account has been deleted |

`[]` for an account whose proof is already exclusive: the reset keeps the mark.

Then reset with `only_if_exclusive: true`, which asks the same question again and
changes nothing when there is a blocker:

```elixir
opts = [reset_credentials: true, only_if_exclusive: true]

case Auth.confirm_user_from_external_proof(user, opts) do
  {:ok, user} -> # reset done: ask email_proven?/1, and sign them in again
  {:error, {:not_exclusive, blockers}} -> # nothing was changed
  {:error, :email_changed} -> # nothing was changed
  {:error, reason} -> # :no_account, :api_only_account, :managed_organization or a changeset
end
```

`{:ok, user}` still needs `email_proven?/1`. A key made between the question and
the reset is counted by the reset itself, which then records the proof without
the mark; so is what a module leaves behind although it was asked to end it,
which nothing can see beforehand. `only_if_exclusive` needs
`reset_credentials: true` and a method: it raises without the one and with
`method: nil`, which records no proof. Both came with `email_proven?/2`, so the
check above for an older core covers them.

`exclusive: false` asks only whether the holder of the address acted. Use it
where it is harmless for another person who can sign into the account to see
what the answer unlocks.

## What writes a proof

| Writer | Method |
|---|---|
| magic-link sign-in, first or later | `"magic_link"` |
| completing a magic-link registration | `"magic_link_registration"` |
| OAuth callback, see below | `"oauth"` |
| `confirm_user_from_external_proof/2`, no `:method` | `"external_proof"` |
| the email change link, for the new address | `"email_change"` |
| the mailed password reset | `"password_reset"` |
| the confirmation link | `"email_link"` |

- **OAuth records a proof only when the provider asserts that it verified the
  account's current address.** A sign-in through a stored link with another
  address, one let in by turning `oauth_require_verified_email` off, and
  Facebook (its `verified` describes the account, not the address) record
  nothing. When one of the last two links a provider account the person's account
  did not have, an `exclusive` proof loses its mark: somebody else may hold that
  provider account. A mailed reset does not bring the mark back while the link is
  there; `reset_credentials: true` does.
- **Never a proof:** an administrator confirming an account or setting its
  email, `Roles.grant_owner/1`, profile edits, imports, fixtures.
- **A password set by somebody else takes the mark off an `exclusive` proof**: an
  administrator's, or one set with no actor from a console or a mix task, since
  whoever set it knows it. The proof itself stays. A mailed password reset brings
  the mark back, when it leaves no other way in (see the table above). The
  person's own password change leaves the mark.
- The confirmation link never replaces a proof that is already trusted.
- **A proof is dropped** when the account's address changes (the change link then
  writes one for the new address) and when the account is unconfirmed. Changing
  an address back does not revive it.
- ⚠️ **An application that writes `users.email` itself, past the kit's
  changesets (a `Repo.update_all`, an `Ecto.Changeset.change/2`, SQL), must set
  `email_proof` to `NULL` in the same write.** The kit drops the proof only on
  its own paths; otherwise a later change back to the proven address would count
  as proven again.

## Being told

`{:email_proven, user, %{method: …, at: …}}` is sent on every new proof:

- on the admin users topic (`PhoenixKit.Admin.Events.subscribe_to_users/0`),
  for a process that acts on any account's proof;
- on the account's own topic
  (`PhoenixKit.Admin.Events.subscribe_to_email_proof/1`), for that person's page.

A LiveView subscribed to the users topic needs a catch-all `handle_info/2`.
The message says that a proof was written, not that it counts: read the user
again and ask `email_proven?/2`. It may arrive before the surrounding
transaction commits, when the write was made inside one.
