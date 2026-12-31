defmodule PhoenixKit.API.Actor do
  @moduledoc """
  Who is calling the API: a key (with its owner and effective scopes), a person's live
  browser session or linked Telegram chat (in process,
  `PhoenixKit.API.Executor.execute_as/5`) or an anonymous public caller.

    * `kind` - `:key` for a verified bearer key, `:user` for a live session or a linked
      Telegram chat, `:anonymous` for a public caller.
    * `source` - the channel a `:user` acts through: `"telegram"` for a linked Telegram
      chat, `nil` for a live session (and for every other kind).
    * `key_uuid`, `key_prefix` - the key, when there is one (`nil` for `:user`).
    * `user_uuid` - the key's owner, or the session's (or linked chat's) user.
    * `scopes` - the key's effective scopes (its own, filtered by the owner's live
      permissions), or the scopes the session's scope holds
      (`PhoenixKit.API.Keys.held_scopes_of/1`).
    * `scope` - the `PhoenixKit.Users.Auth.Scope` those scopes were computed from: the
      owner's `Scope.for_user(owner, narrow: false)` for a key, the session's narrowed
      scope for `:user` (the user's default role's, for a linked chat too), `nil` for an anonymous caller.
      Handlers read it as `ctx.scope`.
    * `personal` - the key is a personal one (`PhoenixKit.API.Keys.Key`'s `personal`): its
      owner's right to personal keys was checked when the actor was built.
      `PhoenixKit.API.Keys.effective_scopes/1` checks it again for an old actor. `false` for
      every other actor.
    * `requires_approval` - every write call of the key (not a read, not a `dry_run`)
      waits for a human, dangerous or not.
    * `awaiting_approval` - the key is the hidden key of an OAuth connection that no owner has
      approved yet (`PhoenixKit.API.OAuth.Grants.awaiting?/1`): the executor refuses every tool
      call of such an actor with `approval_pending`. Set where an actor is built from a token or
      a key row that has a grant (`PhoenixKit.API.OAuth.Tokens.verify/2`,
      `PhoenixKit.API.Confirm.live_actor/1`); `false` for every other actor.
    * `oauth_grant_uuid`, `oauth_client_uuid` - the OAuth connection the call came through
      (`PhoenixKit.API.OAuth.Grant`) and its application (`PhoenixKit.API.OAuth.Client`), for a
      tool that logs or tells apart the applications that call it. Set where `awaiting_approval`
      is; `nil` for every other actor. The client is also `nil` when the grant of the key cannot
      be found.
    * `client_token_hash` - the hash of the client token an anonymous public caller sent in the
      field its tool declares (`PhoenixKit.API.Tool`'s `:client_token`); `nil` when the tool
      declares none or the caller sent none. The raw token is never kept.
    * `rate_limit_per_minute` - the key's own limit (`PhoenixKit.API.Keys.Key`, V238), or
      `nil`: the shared limit. Replaces the shared limit for the key (`PhoenixKit.API.RateLimit`).
    * `ip` - the address the request came from, as a string.

  The default is the least-privileged value: anonymous, no scopes, not personal, no approval. (A
  connection that waits for approval is the opposite case, a key with scopes that may not run
  yet: `awaiting_approval`.)

  `inspect/1` leaves `scope` out: it holds the user (email, name), and the actor sits in
  `conn.assigns` on every API request, where error reports and debug pages print it.
  """

  @derive {Inspect, except: [:scope]}
  defstruct kind: :anonymous,
            source: nil,
            key_uuid: nil,
            key_prefix: nil,
            user_uuid: nil,
            scopes: [],
            scope: nil,
            personal: false,
            requires_approval: false,
            awaiting_approval: false,
            oauth_grant_uuid: nil,
            oauth_client_uuid: nil,
            client_token_hash: nil,
            rate_limit_per_minute: nil,
            ip: nil

  @type t :: %__MODULE__{
          kind: :key | :user | :anonymous,
          source: String.t() | nil,
          key_uuid: String.t() | nil,
          key_prefix: String.t() | nil,
          user_uuid: String.t() | nil,
          scopes: [String.t()],
          scope: PhoenixKit.Users.Auth.Scope.t() | nil,
          personal: boolean(),
          requires_approval: boolean(),
          awaiting_approval: boolean(),
          oauth_grant_uuid: String.t() | nil,
          oauth_client_uuid: String.t() | nil,
          client_token_hash: String.t() | nil,
          rate_limit_per_minute: pos_integer() | nil,
          ip: String.t() | nil
        }
end
