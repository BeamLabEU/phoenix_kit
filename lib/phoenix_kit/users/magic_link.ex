defmodule PhoenixKit.Users.MagicLink do
  @moduledoc """
  Magic Link authentication system for PhoenixKit.

  Magic Link provides passwordless authentication where users receive a secure
  link via email that allows them to log in without entering a password.

  ## Features

  - **Passwordless Authentication**: Users log in with just their email
  - **Secure Token System**: Uses existing UserToken infrastructure
  - **Time-Limited Links**: Magic links expire after a configurable period
  - **Optional Integration**: Works alongside existing password authentication
  - **Email Verification**: Links are sent to the user's email address
  - **Auto-Confirmation**: Unconfirmed users are automatically confirmed upon magic link use

  ## Usage

      # Generate and send magic link
      case PhoenixKit.Users.MagicLink.generate_magic_link(email) do
        {:ok, user, token} ->
          # Send email with magic link
          PhoenixKit.Mailer.send_magic_link_email(user, token)
          {:ok, user}

        {:error, :user_not_found} ->
          # Handle unknown email
          {:error, :invalid_email}
      end

      # Verify magic link token
      case PhoenixKit.Users.MagicLink.verify_magic_link(token) do
        {:ok, user} ->
          # Log user in
          {:ok, user}

        {:error, :invalid_token} ->
          # Handle invalid/expired token
          {:error, :expired_link}
      end

  ## Security Considerations

  - Magic link tokens are single-use (automatically deleted after use)
  - Short expiry time (default: 15 minutes) to minimize exposure
  - Tokens are hashed before storage in database
  - Email address verification ensures link goes to correct recipient
  - Integration with existing user session management

  ## Configuration

  Magic link expiry can be configured in your application:

      # config/config.exs
      config :phoenix_kit,
        magic_link_for_login_expiry_minutes: 15
  """

  alias PhoenixKit.Config
  alias PhoenixKit.PubSub.Manager
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.{User, UserToken}
  alias PhoenixKit.Users.RateLimiter
  alias PhoenixKit.Utils.Routes

  import Ecto.Query

  @magic_link_context "magic_link"

  @doc """
  Generates a magic link for the given email address.

  This function includes rate limiting protection to prevent token enumeration attacks.
  After exceeding the rate limit (default: 3 requests per 5 minutes), subsequent
  requests will be rejected with `{:error, :rate_limit_exceeded}`.

  Returns `{:ok, user, token}` if the user exists and rate limit is not exceeded,
  `{:error, :user_not_found}` if no user is found with that email, or
  `{:error, :rate_limit_exceeded}` if the rate limit has been exceeded.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.generate_magic_link("user@example.com")
      {:ok, %User{}, "magic_link_token_here"}

      iex> PhoenixKit.Users.MagicLink.generate_magic_link("nonexistent@example.com")
      {:error, :user_not_found}

      iex> PhoenixKit.Users.MagicLink.generate_magic_link("user@example.com")
      {:error, :rate_limit_exceeded}
  """
  def generate_magic_link(email, ip_address \\ nil) when is_binary(email) do
    case request_magic_link(email, ip_address) do
      {:ok, user, token, _request_id} -> {:ok, user, token}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Like `generate_magic_link/2`, but also returns the request's id: the uuid of
  the stored token row (never the token itself, never derived from it).

  The page that asked for the link subscribes to `request_topic/1` of that id,
  and `redeem_magic_link/1` returns the same id when the link is used, so the
  controller that signs the person in can tell the waiting page
  (`broadcast_redeemed/2`). A new request revokes the previous links, so only
  the page of the latest request is told.
  """
  @spec request_magic_link(String.t(), String.t() | nil) ::
          {:ok, User.t(), String.t(), String.t()} | {:error, term()}
  def request_magic_link(email, ip_address \\ nil) when is_binary(email) do
    email = String.trim(email) |> String.downcase()

    # Check rate limit before attempting to generate magic link
    case RateLimiter.check_magic_link_rate_limit(email, ip_address) do
      :ok ->
        case Auth.get_user_by_email(email) do
          %User{api_only: false, managed_by_members: false} = user ->
            # Revoke any existing magic link tokens for this user
            revoke_magic_links(user)

            # Generate new magic link token
            {token, user_token} = UserToken.build_email_token(user, @magic_link_context)

            case repo().insert(user_token) do
              {:ok, %UserToken{uuid: request_id}} ->
                {:ok, user, token, request_id}

              {:error, changeset} ->
                {:error, changeset}
            end

          _no_account_or_service_user ->
            # No such account, or a service user (`api_only`, no web sign-in): the same
            # answer and the same work for both, so nothing tells them apart.
            # Perform a fake token generation to prevent timing attacks
            # This takes similar time as real token generation
            _fake_token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

            {:error, :user_not_found}
        end

      {:error, :rate_limit_exceeded} ->
        {:error, :rate_limit_exceeded}
    end
  end

  @doc """
  Verifies a magic link token and returns the associated user.

  The token is automatically deleted after successful verification (single-use).

  If the user's email is not yet confirmed, this function will automatically
  confirm the user, since clicking the magic link proves email ownership.

  Returns `{:ok, user}` if the token is valid, or `{:error, :invalid_token}`
  if the token is invalid, expired, or already used.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.verify_magic_link("valid_token")
      {:ok, %User{}}

      iex> PhoenixKit.Users.MagicLink.verify_magic_link("invalid_token")
      {:error, :invalid_token}
  """
  def verify_magic_link(token) when is_binary(token) do
    case redeem_magic_link(token) do
      {:ok, user, _request_id} -> {:ok, user}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Like `verify_magic_link/1`, but also returns the request's id (see
  `request_magic_link/2`), so the caller can `broadcast_redeemed/2` to the
  page that asked for the link.
  """
  @spec redeem_magic_link(String.t()) :: {:ok, User.t(), String.t()} | {:error, :invalid_token}
  def redeem_magic_link(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(:sha256, decoded_token)
        expiry_minutes = get_expiry_minutes()

        # Create query specifically for magic links with minute-based expiry
        query =
          from token in UserToken,
            join: user in assoc(token, :user),
            where:
              token.token == ^hashed_token and
                token.context == ^@magic_link_context and
                token.inserted_at > ago(^expiry_minutes, "minute") and
                token.sent_to == user.email and
                user.api_only == false and user.managed_by_members == false,
            select: {user, token}

        case repo().one(query) do
          {user, user_token} ->
            # Single-use: delete by uuid and branch on the row count, so a
            # concurrent replay of the same link loses cleanly instead of
            # raising StaleEntryError.
            case repo().delete_all(from(t in UserToken, where: t.uuid == ^user_token.uuid)) do
              {1, _} ->
                # Auto-confirm user on magic link authentication
                {:ok, user} = confirm_user_if_needed(user)
                {:ok, user, user_token.uuid}

              _ ->
                {:error, :invalid_token}
            end

          nil ->
            {:error, :invalid_token}
        end

      :error ->
        {:error, :invalid_token}
    end
  end

  @doc """
  The PubSub topic of one magic-link request (`request_magic_link/2`).

  Only the server knows a request id: it is a token row's uuid, kept in the
  waiting page's state and, in the page's address, only encrypted.
  """
  @spec request_topic(String.t()) :: String.t()
  def request_topic(request_id) when is_binary(request_id),
    do: "phoenix_kit:magic_link_request:" <> request_id

  @doc """
  Subscribes the calling process to `request_topic/1` of `request_id`. It then
  receives `{:magic_link_redeemed, return_to}` when that link is used.
  """
  @spec subscribe_request(String.t()) :: :ok | {:error, term()}
  def subscribe_request(request_id), do: Manager.subscribe(request_topic(request_id))

  @doc "Stops `subscribe_request/1`."
  @spec unsubscribe_request(String.t()) :: :ok
  def unsubscribe_request(request_id), do: Manager.unsubscribe(request_topic(request_id))

  @doc """
  Tells the page that asked for the link that it was used. `return_to` is
  passed on only when it is a local path (`Routes.local_path?/1`), else `nil`.
  The message carries no token and no user, only where the link sent the
  person; the PubSub is cluster-wide, so the page may sit on another node.
  """
  @spec broadcast_redeemed(String.t(), String.t() | nil) :: :ok | {:error, term()}
  def broadcast_redeemed(request_id, return_to) when is_binary(request_id) do
    return_to = if Routes.local_path?(return_to), do: return_to
    Manager.broadcast(request_topic(request_id), {:magic_link_redeemed, return_to})
  end

  @doc """
  The lifetime of a login link, in minutes
  (`config :phoenix_kit, magic_link_for_login_expiry_minutes:`, default 15).
  """
  @spec expiry_minutes() :: integer()
  def expiry_minutes, do: get_expiry_minutes()

  @doc """
  Revokes all active magic link tokens for a user.

  This is useful when:
  - Generating a new magic link (only one should be active)
  - User logs in via other means (invalidate pending magic links)
  - Security concerns require invalidating all passwordless access

  ## Examples

      iex> PhoenixKit.Users.MagicLink.revoke_magic_links(user)
      :ok
  """
  def revoke_magic_links(%User{} = user) do
    query =
      from t in UserToken,
        where: t.user_uuid == ^user.uuid and t.context == ^@magic_link_context

    repo().delete_all(query)
    :ok
  end

  @doc """
  Checks if magic link authentication is enabled for the application.

  This can be used in controllers and views to conditionally show magic link UI.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.enabled?()
      true
  """
  def enabled? do
    # Magic link is always available as it uses existing token infrastructure
    true
  end

  @doc """
  Gets the number of active magic link tokens for a user.

  Useful for debugging or administrative interfaces.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.active_magic_links_count(user)
      1
  """
  def active_magic_links_count(%User{} = user) do
    expiry_minutes = get_expiry_minutes()

    query =
      from t in UserToken,
        where:
          t.user_uuid == ^user.uuid and
            t.context == ^@magic_link_context and
            t.inserted_at > ago(^expiry_minutes, "minute")

    repo().aggregate(query, :count)
  end

  @doc """
  Generates a magic link URL for the given token.

  This is a convenience function to construct the full URL that should be
  included in magic link emails.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.magic_link_url("token123")
      "http://localhost:4000{prefix}/users/magic-link/token123"

      # Where {prefix} is the configured PhoenixKit URL prefix
  """
  def magic_link_url(token) when is_binary(token) do
    Routes.url("/users/magic-link/#{token}")
  end

  @doc """
  Cleans up expired magic link tokens.

  This function can be called periodically (e.g., via a scheduled job) to
  remove expired tokens from the database.

  Returns the number of tokens deleted.

  ## Examples

      iex> PhoenixKit.Users.MagicLink.cleanup_expired_tokens()
      5  # 5 expired tokens were deleted
  """
  def cleanup_expired_tokens do
    expiry_minutes = get_expiry_minutes()

    query =
      from t in UserToken,
        where:
          t.context == ^@magic_link_context and
            t.inserted_at <= ago(^expiry_minutes, "minute")

    {deleted_count, _} = repo().delete_all(query)
    deleted_count
  end

  # Get configured expiry time in minutes
  defp get_expiry_minutes do
    Config.get(:magic_link_for_login_expiry_minutes, 15)
  end

  # Auto-confirm user if not yet confirmed
  # If user can click the magic link, they have proven email ownership
  defp confirm_user_if_needed(%User{confirmed_at: nil} = user) do
    case Auth.confirm_user_from_external_proof(user, method: "magic_link") do
      {:ok, confirmed_user} ->
        PhoenixKit.Activity.log(%{
          action: "user.email_confirmed",
          module: "users",
          mode: "auto",
          actor_uuid: confirmed_user.uuid,
          resource_type: "user",
          resource_uuid: confirmed_user.uuid,
          metadata: %{"method" => "magic_link", "actor_role" => "user"}
        })

        {:ok, confirmed_user}

      {:error, _changeset} ->
        {:ok, user}
    end
  end

  # Every sign-in through a link is a fresh proof of the address.
  defp confirm_user_if_needed(%User{} = user),
    do: Auth.confirm_user_from_external_proof(user, method: "magic_link")

  # Get configured repo module
  defp repo do
    Config.get(:repo, nil)
  end
end
