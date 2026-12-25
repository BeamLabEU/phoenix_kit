defmodule PhoenixKit.Users.MagicLinkRegistration do
  @moduledoc """
  Two-step user registration via Magic Link email.

  Flow:
  1. User enters email
  2. Receives magic link via email
  3. Clicks link to complete registration with profile details
  """

  import Ecto.Query, warn: false

  require Logger
  alias PhoenixKit.RepoHelper, as: Repo

  alias PhoenixKit.Config
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.{User, UserToken}
  alias PhoenixKit.Users.EmailDomain
  alias PhoenixKit.Users.RateLimiter
  alias PhoenixKit.Users.Referrals
  alias PhoenixKit.Users.Setup
  alias PhoenixKit.Users.WelcomeEmail
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes

  @magic_link_registration_context "magic_link_registration"

  @doc """
  Sends a registration magic link to the specified email address.

  Rate-limited on the same buckets as password registration — this is a
  registration entry point, and it was the one public auth endpoint with no
  limit at all. `ip_address` is optional only because callers without peer data
  exist; pass it whenever you have it, or a single client can spread its
  attempts across unlimited addresses.
  """
  def send_registration_link(email, ip_address \\ nil, opts \\ []) when is_binary(email) do
    email = String.trim(email) |> String.downcase()

    # BEFORE the lookup, deliberately. Limiting after it would throttle only
    # addresses that resolve to no user, which turns the identical
    # success/already-registered responses back into an existence oracle via
    # timing — the exact shape password reset had to be fixed for.
    with true <- valid_email?(email),
         :ok <- RateLimiter.check_registration_rate_limit(email, ip_address, site_wide: true),
         # After the limiter (a refused request costs no DNS lookup) and before
         # the account lookup (the answer is about the domain, for everyone).
         :ok <- EmailDomain.check(email),
         nil <- Auth.get_user_by_email(email) do
      generate_and_send_token(email, opts[:locale], opts[:return_to])
    else
      false -> {:error, :invalid_email}
      {:error, :rate_limit_exceeded} -> {:error, :rate_limit_exceeded}
      {:error, :no_mail_host} -> {:error, :no_mail_host}
      %User{} -> {:error, :email_already_exists}
    end
  end

  @doc """
  Verifies a magic link registration token.
  """
  def verify_registration_token(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(:sha256, decoded_token)
        expiry_minutes = get_expiry_minutes()

        query =
          from t in UserToken,
            where:
              t.token == ^hashed_token and
                t.context == ^@magic_link_registration_context and
                t.inserted_at > ago(^expiry_minutes, "minute"),
            select: t

        case Repo.one(query) do
          %UserToken{sent_to: email} = _token ->
            {:ok, email}

          nil ->
            {:error, :invalid_token}
        end

      :error ->
        {:error, :invalid_token}
    end
  end

  @doc """
  Completes user registration using a magic link token.

  `opts[:first_owner]` is the completing request's claim
  (`PhoenixKit.Users.Setup.claim_from_socket/2`); without it the request is
  held to `Setup.public_claim/0`, so on an install with no Owner yet the
  registration is refused unless the claim is the local dev case.
  """
  def complete_registration(token, attrs, ip_address \\ nil, opts \\ [])
      when is_binary(token) and is_map(attrs) do
    case verify_registration_token(token) do
      {:ok, email} ->
        case Auth.get_user_by_email(email) do
          %User{} ->
            delete_registration_token(token)
            {:error, :email_already_exists}

          nil ->
            do_complete_registration(email, attrs, ip_address, token, opts)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Deletes a registration token.
  """
  def delete_registration_token(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(:sha256, decoded_token)

        query =
          from t in UserToken,
            where: t.token == ^hashed_token and t.context == ^@magic_link_registration_context

        Repo.delete_all(query)
        :ok

      :error ->
        :ok
    end
  end

  @doc """
  Generates a registration magic link URL, carrying `return_to` when given (the
  visitor was headed somewhere when they asked for the link; the query is
  sanitized by `Routes.return_to_query/1`).
  """
  def registration_link_url(token, return_to \\ nil) when is_binary(token) do
    Routes.url("/users/register/verify/#{token}") <> Routes.return_to_query(return_to)
  end

  @doc """
  Cleans up expired registration tokens.
  """
  def cleanup_expired_tokens do
    expiry_minutes = get_expiry_minutes()

    query =
      from t in UserToken,
        where:
          t.context == ^@magic_link_registration_context and
            t.inserted_at <= ago(^expiry_minutes, "minute")

    {deleted_count, _} = Repo.delete_all(query)
    deleted_count
  end

  # Private functions

  defp generate_and_send_token(email, page_locale, return_to) do
    {token, user_token} =
      UserToken.build_email_token_for_context(email, @magic_link_registration_context)

    case Repo.insert(user_token) do
      {:ok, _} ->
        # No account yet, so no saved language: the page's, else the site's.
        locale = RecipientLocale.for_mail(email, page_locale)

        registration_url =
          RecipientLocale.in_locale(locale, fn -> registration_link_url(token, return_to) end)

        case send_registration_email(email, registration_url, locale) do
          {:ok, _} ->
            {:ok, email, token}

          # The send raised or exited inside the adapter: the relay may already
          # have taken the message (an exit after SMTP DATA, an HTTP timeout),
          # so the link in it must keep working. The token expires on its own.
          {:error, {:delivery_exception, _} = reason} ->
            {:error, reason}

          {:error, reason} ->
            delete_registration_token(token)
            {:error, reason}
        end

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp do_complete_registration(email, attrs, ip_address, token, opts) do
    {referral_code, attrs} = Map.pop(attrs, "referral_code")

    # `confirmed_at` is NOT settable here: `registration_changeset/3` casts a
    # fixed allowlist that omits it, so putting it in attrs was silently
    # dropped. The account is confirmed explicitly after insert instead.
    attrs = Map.put(attrs, "email", email)

    track_geolocation = Settings.get_boolean_setting("track_registration_geolocation", false)

    # Not limited again: the request for this link was (address, IP and the
    # site-wide cap), and holding the token proves the address. Charging the
    # address bucket here as well left a person two tries at the form before
    # "too many registration attempts".
    #
    # A public door: while there is no Owner, only the claim the page built
    # (`PhoenixKit.Users.Setup`) can let this account become it; without one
    # the sign-up is refused.
    register_opts = [
      rate_limit: false,
      first_owner: Keyword.get(opts, :first_owner, Setup.public_claim())
    ]

    result =
      if track_geolocation && ip_address do
        Auth.register_user_with_geolocation(attrs, ip_address, register_opts)
      else
        Auth.register_user(attrs, ip_address, register_opts)
      end

    case result do
      {:ok, user} ->
        if referral_code do
          process_referral_code(user, referral_code)
        end

        delete_registration_token(token)

        # Clicking the emailed link already proved control of this inbox, so
        # the account is confirmed. Without this the user is auto-logged-in and
        # immediately parked at /users/confirm — and this flow never sends a
        # confirmation email, so there is no link to click and the only way out
        # is the resend form.
        {:ok, confirm_registered_user(user)}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp confirm_registered_user(user) do
    case Auth.confirm_magic_link_registration(user) do
      {:ok, confirmed} ->
        # The reader's click proved the address, so the welcome email goes out.
        WelcomeEmail.after_confirmation(confirmed)
        confirmed

      {:error, reason} ->
        Logger.warning(
          "[PhoenixKit] magic-link registration could not confirm #{user.uuid}: #{inspect(reason)}"
        )

        user
    end
  end

  defp send_registration_email(email, registration_url, locale) do
    temp_user = %{email: email}
    Auth.UserNotifier.deliver_magic_link_registration(temp_user, registration_url, locale: locale)
  end

  defp process_referral_code(user, referral_code) when is_binary(referral_code) do
    if Code.ensure_loaded?(Referrals) do
      Referrals.record_signup_use(user, referral_code)
    end

    :ok
  end

  defp valid_email?(email) when is_binary(email) do
    String.match?(email, ~r/^[^\s]+@[^\s]+\.[^\s]+$/)
  end

  def get_expiry_minutes do
    Config.get(:magic_link_for_registration_expiry_minutes, 30)
  end
end
