defmodule PhoenixKit.Users.Auth.UserToken do
  @moduledoc """
  User token schema for PhoenixKit authentication system.

  This schema handles various types of tokens used for user authentication and verification:

  ## Token Types

  - **Session tokens**: For maintaining user sessions (valid until 60 days without use,
    `PhoenixKit.Users.Auth.SessionValidity`)
  - **Email confirmation tokens**: For account verification (7 days validity)
  - **Password reset tokens**: For secure password recovery (1 hour validity)
  - **Email change tokens**: For confirming new email addresses (7 days validity)
  - **Magic link tokens**: For passwordless authentication (15 minutes validity per industry security standards)

  ## Security Features

  - Tokens are hashed using SHA256 before storage
  - Different expiry policies for different token types
  - Secure random token generation (48 bytes for enhanced security)
  - Context-based token management for isolation
  - Short-lived magic links (15 minutes) minimize security exposure
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix
  import Ecto.Query
  require PhoenixKit.Users.Auth.SessionValidity, as: SessionValidity

  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.OrganizationManager
  alias PhoenixKit.Utils.SessionFingerprint

  @hash_algorithm :sha256
  # 48 bytes = ~64 chars after base64 - enhanced security for passwordless auth
  @rand_size 48

  # It is very important to keep the reset password token expiry short,
  # since someone with access to the email may take over the account.
  @reset_password_validity_in_hours 1
  @confirm_validity_in_days 7
  @change_email_validity_in_days 7
  # Magic links expire in 15 minutes for security (actual verification in MagicLink module)
  @magic_link_validity_in_minutes 15

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  schema "phoenix_kit_users_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    field :ip_address, :string
    field :user_agent_hash, :string
    field :browser, :string
    field :os, :string
    # The role this SESSION acts as (`PhoenixKit.Users.ActiveRole`); `nil` is
    # the default role. Session tokens only.
    field :active_role_uuid, UUIDv7
    field :acting_session_uuid, UUIDv7
    field :organization_manager_uuid, UUIDv7
    # When the session was last used (V239), moved forward at most about once a day; every
    # session expiry check reads it (`SessionValidity`). `inserted_at` stays the sign-in.
    field :last_used_at, :utc_datetime

    belongs_to :user, PhoenixKit.Users.Auth.User,
      foreign_key: :user_uuid,
      references: :uuid,
      type: UUIDv7

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix' default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.

  ## Session Fingerprinting

  The token can optionally include session fingerprinting data to prevent
  session hijacking. Pass a `fingerprint` option with `ip_address` and
  `user_agent_hash` to enable this feature.

  ## Options

    * `:fingerprint` - A `%SessionFingerprint{}` struct with `:ip_address` and `:user_agent_hash` fields
    * `:browser` / `:os` - readable device name (e.g. `"Safari"` / `"iOS"`) for the sessions UI
    * `:inherit_session` - what a session this one CONTINUES lends (a cross-domain handoff,
      `PhoenixKit.Handoff`): a map with its `:user_uuid`, `:inserted_at`, `:last_used_at` and
      `:active_role_uuid`. The new token takes the `inserted_at`, the `last_used_at` and the
      `active_role_uuid`, so every rule that reads a session's age, idle time or acting role sees
      the original's. The session must be the same account's and must not be dated later than now;
      anything else (another account's, a future one, no map at all) is ignored and the token is a
      normal new one, as it is without the option (every other caller): the age of now, the
      default role. A `:last_used_at` that is missing, in the future or before the `inserted_at`
      is taken as the `inserted_at`.

  ## Examples

      # Without fingerprinting (backward compatible)
      {token, user_token} = build_session_token(user)

      # With fingerprinting
      fingerprint = SessionFingerprint.create_fingerprint(conn)
      {token, user_token} = build_session_token(user, fingerprint: fingerprint)

  """
  def build_session_token(user, opts \\ []) do
    token = :crypto.strong_rand_bytes(@rand_size)
    fingerprint = Keyword.get(opts, :fingerprint)
    {ip_address, user_agent_hash} = extract_fingerprint_attrs(fingerprint)

    {inserted_at, last_used_at, active_role_uuid} =
      inherited(Keyword.get(opts, :inherit_session), user.uuid)

    user_token = %UserToken{
      token: token,
      context: "session",
      user_uuid: user.uuid,
      inserted_at: inserted_at,
      last_used_at: last_used_at || DateTime.truncate(DateTime.utc_now(), :second),
      active_role_uuid: active_role_uuid,
      ip_address: ip_address,
      user_agent_hash: user_agent_hash,
      # Readable device name for the sessions UI (V148). Captured separately
      # from the fingerprint, which only keeps the *hashed* UA.
      browser: Keyword.get(opts, :browser),
      os: Keyword.get(opts, :os)
    }

    {token, user_token}
  end

  # `nil` for `inserted_at` is what the schema's timestamps fill with now (and `nil` for
  # `last_used_at` is now). A session that is not this account's, or is dated in the future,
  # lends nothing: the sign-in is a normal one.
  defp inherited(
         %{user_uuid: user_uuid, inserted_at: %DateTime{} = inserted_at} = session,
         user_uuid
       )
       when not is_nil(user_uuid) do
    now = DateTime.utc_now()

    if DateTime.compare(inserted_at, now) == :gt,
      do: {nil, nil, nil},
      else:
        {inserted_at, inherited_last_used(Map.get(session, :last_used_at), inserted_at, now),
         Map.get(session, :active_role_uuid)}
  end

  defp inherited(_none, _user_uuid), do: {nil, nil, nil}

  # The source's last use, kept between its sign-in and now; anything else is its sign-in.
  defp inherited_last_used(%DateTime{} = last_used_at, inserted_at, now) do
    if DateTime.compare(last_used_at, inserted_at) == :lt or
         DateTime.compare(last_used_at, now) == :gt,
       do: inserted_at,
       else: last_used_at
  end

  defp inherited_last_used(_missing, inserted_at, _now), do: inserted_at

  defp extract_fingerprint_attrs(%SessionFingerprint{} = fp) do
    {fp.ip_address, fp.user_agent_hash}
  end

  defp extract_fingerprint_attrs(%{} = fp) do
    {fp[:ip_address] || fp["ip_address"], fp[:user_agent_hash] || fp["user_agent_hash"]}
  end

  defp extract_fingerprint_attrs(_), do: {nil, nil}

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The token is valid if it matches the value in the database and it has
  not expired (60 days without use, `PhoenixKit.Users.Auth.SessionValidity`).
  """
  def verify_session_token_query(token) do
    {:ok, session_user_query(by_token_and_context_query(token, "session"))}
  end

  @doc """
  Like `verify_session_token_query/1`, for a session known by the `uuid` of its token
  row instead of the token itself (`PhoenixKit.Users.Auth.SessionRef`). The same rules
  apply: a `"session"` row that has not expired, of a user who is not a service user,
  and the user carries the session's `active_role_uuid`.

  `token_uuid` must be a valid UUID; the caller checks it.
  """
  def verify_session_token_uuid_query(token_uuid) do
    {:ok, session_user_query(from(UserToken, where: [uuid: ^token_uuid, context: "session"]))}
  end

  @doc """
  The query for the session `token_uuid` of the account `user_uuid`, when it is a live one: a
  plain `"session"` row (no acting organization) that has not expired, by the same rule
  `verify_session_token_query/1` applies (`SessionValidity.alive?/1`). What `PhoenixKit.Handoff` looks up at redeem, to give the
  session it signs in the age and the acting role of the one it continues.

  `token_uuid` and `user_uuid` must be valid UUIDs; the caller checks them.
  """
  def live_session_query(token_uuid, user_uuid) do
    from token in UserToken,
      where: token.uuid == ^token_uuid and token.user_uuid == ^user_uuid,
      where: token.context == "session",
      where: is_nil(token.acting_session_uuid) and is_nil(token.organization_manager_uuid),
      where: SessionValidity.alive?(token)
  end

  # `active_role_uuid` rides along on the user's virtual field: the two session
  # queries above are the ONLY writers of `%User{active_role_uuid: _}`, which is
  # how a per-session value reaches `Scope.for_user/1` without every caller
  # learning about tokens. `nil` — a session that never switched, or a user
  # loaded any other way — resolves to the default role, never to the
  # union. See `PhoenixKit.Users.ActiveRole`.
  defp session_user_query(session_tokens) do
    from token in session_tokens,
      join: user in assoc(token, :user),
      left_join: root in UserToken,
      on: root.uuid == token.acting_session_uuid,
      left_join: person in User,
      on: person.uuid == root.user_uuid,
      left_join: manager in OrganizationManager,
      on:
        manager.uuid == token.organization_manager_uuid and
          manager.organization_uuid == user.uuid and manager.user_uuid == person.uuid,
      where: SessionValidity.alive?(token),
      # A service user (`api_only`) has no web session, whatever a token row says: this
      # query is how every plug, LiveView mount and multi-account read resolves a
      # session, so a token minted before the flag was set, or by a door nobody guarded,
      # reads as "nobody is signed in".
      where: user.api_only == false,
      where: ^eligible_session(),
      select: user,
      select_merge: %{
        active_role_uuid: token.active_role_uuid,
        acting_user_uuid: person.uuid,
        acting_session_uuid: token.acting_session_uuid,
        organization_manager_uuid: token.organization_manager_uuid
      }
  end

  defp eligible_session do
    ordinary = ordinary_session()
    organization = managed_session()
    root = active_person_session()
    dynamic(^ordinary or (^organization and ^root))
  end

  defp ordinary_session do
    dynamic(
      [token, user],
      user.managed_by_members == false and is_nil(token.acting_session_uuid) and
        is_nil(token.organization_manager_uuid)
    )
  end

  defp managed_session do
    dynamic(
      [_token, user, _root, _person, manager],
      user.managed_by_members == true and user.account_type == "organization" and
        user.is_active == true and not is_nil(manager.uuid)
    )
  end

  defp active_person_session do
    dynamic(
      [_token, _user, root, person],
      root.context == "session" and
        SessionValidity.alive?(root) and
        is_nil(root.acting_session_uuid) and is_nil(root.organization_manager_uuid) and
        person.is_active == true and person.account_type == "person" and
        person.api_only == false and person.managed_by_members == false
    )
  end

  @doc """
  Builds a token and its hash to be delivered to the user's email.

  The non-hashed token is sent to the user email while the
  hashed part is stored in the database. The original token cannot be reconstructed,
  which means anyone with read-only access to the database cannot directly use
  the token in the application to gain access. Furthermore, if the user changes
  their email in the system, the tokens sent to the previous email are no longer
  valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(user, context) do
    build_hashed_token(user, context, user.email)
  end

  @doc """
  Generates a token for email-based operations without requiring a user struct.

  This is useful for pre-registration flows like magic link registration where
  the user doesn't exist yet.

  ## Examples

      iex> build_email_token_for_context("user@example.com", "magic_link_registration")
      {"encoded_token", %UserToken{}}
  """
  def build_email_token_for_context(email, context)
      when is_binary(email) and is_binary(context) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: email,
       user_uuid: nil
     }}
  end

  defp build_hashed_token(user, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       user_uuid: user.uuid
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The given token is valid if it matches its hashed counterpart in the
  database and the user email has not changed. This function also checks
  if the token is being used within a certain period, depending on the
  context. The default contexts supported by this function are either
  "confirm", for account confirmation emails, and "reset_password",
  for resetting the password. For verifying requests to change the email,
  see `verify_change_email_token_query/2`.
  """
  def verify_email_token_query(token, context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)
        {amount, unit} = validity_for_context(context)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            join: user in assoc(token, :user),
            where:
              token.inserted_at > ago(^amount, ^unit) and token.sent_to == user.email and
                user.api_only == false and user.managed_by_members == false,
            select: user

        {:ok, query}

      :error ->
        :error
    end
  end

  defp validity_for_context("confirm"), do: {@confirm_validity_in_days, "day"}
  defp validity_for_context("reset_password"), do: {@reset_password_validity_in_hours, "hour"}
  # Magic link expires in 15 minutes per industry security standards
  defp validity_for_context("magic_link"), do: {@magic_link_validity_in_minutes, "minute"}

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  This is used to validate requests to change the user
  email. It is different from `verify_email_token_query/2` precisely because
  `verify_email_token_query/2` validates the email has not changed, which is
  the starting point by this function.

  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def verify_change_email_token_query(token, "change:" <> _ = context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            join: user in assoc(token, :user),
            where: user.api_only == false and user.managed_by_members == false,
            where: token.inserted_at > ago(@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Returns the token struct for the given token value and context.
  """
  def by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end

  @doc """
  Gets all tokens for the given user for the given contexts.
  """
  def by_user_and_contexts_query(user, :all) do
    from t in UserToken, where: t.user_uuid == ^user.uuid
  end

  def by_user_and_contexts_query(user, [_ | _] = contexts) do
    from t in UserToken, where: t.user_uuid == ^user.uuid and t.context in ^contexts
  end
end
