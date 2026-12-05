defmodule PhoenixKitWeb.Users.MagicLinkVerify do
  @moduledoc """
  Controller for handling magic link verification and authentication.

  This controller handles the server-side verification of magic link tokens
  when users click on the links received via email.
  """
  use PhoenixKitWeb, :controller

  alias PhoenixKit.Utils.Routes

  alias PhoenixKit.Users.MagicLink
  alias PhoenixKitWeb.Users.Auth, as: UserAuth

  @doc """
  Verifies a magic link token and logs the user in.

  This is the endpoint that magic link URLs point to. It:
  1. Verifies the token is valid and not expired
  2. Logs the user in by creating a session
  3. Redirects to the appropriate post-login destination
  4. Handles invalid/expired tokens gracefully
  """
  def verify(conn, %{"token" => token} = params) do
    if UserAuth.magic_link_login_enabled?() do
      do_verify(conn, token, params)
    else
      # In-flight links stop working too. Turning passwordless sign-in off means
      # no more magic-link logins, not no new ones from today — otherwise every
      # token already sitting in an inbox is a way around the setting. They are
      # short-lived, so the window this affects is small.
      conn
      |> put_flash(:error, gettext("Magic link sign-in is currently disabled."))
      |> redirect(to: Routes.path("/users/log-in"))
    end
  end

  def verify(conn, _params) do
    conn
    |> put_flash(:error, gettext("Invalid magic link. Please request a new one."))
    |> redirect(to: Routes.path("/users/log-in"))
  end

  defp do_verify(conn, token, params) do
    case MagicLink.redeem_magic_link(token) do
      {:ok, user, request_id} ->
        # A magic-link user just proved control of their own inbox on this
        # device, so the session persists by default — without the remember-me
        # cookie the login rides a browser-session cookie that mobile browsers
        # drop overnight. There's no checkbox to tick when arriving from an
        # email, so this follows the site-wide policy setting.
        # log_in_user/3 reads :user_return_to from the session, so stash the
        # (re-sanitized) destination the emailed link carried before signing in.
        token_before = get_session(conn, :user_token)

        conn =
          conn
          |> maybe_store_return_to(params["return_to"])
          |> put_flash(:info, gettext("Successfully logged in with magic link!"))
          |> UserAuth.log_in_user(user, UserAuth.remember_me_params())

        notify_waiting_page(conn, token_before, request_id, params["return_to"])
        conn

      {:error, :invalid_token} ->
        conn
        |> put_flash(
          :error,
          gettext("Magic link is invalid or has expired. Please request a new one.")
        )
        |> redirect(to: Routes.path("/users/log-in"))
    end
  end

  # Tell the page that asked for this link (`PhoenixKitWeb.Users.MagicLink`,
  # possibly another tab, device or node) that it was used, so it can follow.
  # Only after a sign-in actually happened: `log_in_user/3` refuses some
  # accounts (deactivated, service users) and halts without a new session
  # token. The message carries the sanitized `return_to` and nothing else;
  # the waiting page gets a session only from its own browser's cookie.
  defp notify_waiting_page(conn, token_before, request_id, return_to) do
    token = get_session(conn, :user_token)

    if token && token != token_before do
      MagicLink.broadcast_redeemed(request_id, return_to)
    end
  end

  defp maybe_store_return_to(conn, return_to) do
    if Routes.local_path?(return_to) do
      put_session(conn, :user_return_to, return_to)
    else
      conn
    end
  end
end
