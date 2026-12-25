defmodule PhoenixKitWeb.Users.EmailNotSentFeedbackTest do
  @moduledoc """
  Pages that send an account email and then say so.

  The send answers `{:error, _}` when no mail went out (a mailer that cannot send, a
  template that cannot be rendered) instead of raising. Three pages dropped that
  answer and reported success: the person waited for a link that was not coming.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Routes

  @password "ValidPassword123!"

  setup do
    # A template path that is not a path makes the override lookup raise, so
    # every templated send answers `{:error, {:render_failed, _}}`.
    previous = Application.fetch_env(:phoenix_kit, :template_paths)
    Application.put_env(:phoenix_kit, :template_paths, [:not_a_path])

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :template_paths, value)
        :error -> Application.delete_env(:phoenix_kit, :template_paths)
      end
    end)

    :ok
  end

  defp unique_email, do: "not-sent-#{System.unique_integer([:positive])}@example.com"

  defp login_conn(conn, user) do
    token = Auth.generate_user_session_token(user)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:user_token, token)
    |> Plug.Conn.put_session(:live_socket_id, "phoenix_kit_sessions:#{Base.url_encode64(token)}")
  end

  test "profile settings: an email change whose mail did not go out says so", %{conn: conn} do
    user = F.person()
    {:ok, view, _html} = live(login_conn(conn, user), Routes.path("/profile/settings"))
    view |> element("button[phx-click=toggle_email_form]") |> render_click()

    {html, _log} =
      with_log(fn ->
        view
        |> element("#profile-user-settings-account-email-form")
        |> render_submit(%{
          "current_password" => @password,
          "user" => %{"email" => unique_email()}
        })
      end)

    assert html =~ "The confirmation email could not be sent"
    refute html =~ "has been sent to the new address"
  end

  test "the parked confirmation page: an email change whose mail did not go out says so",
       %{conn: conn} do
    {:ok, _} = Settings.update_boolean_setting("require_email_confirmation", true)
    {:ok, user} = Auth.register_user(%{email: unique_email(), password: @password})
    new_email = unique_email()

    {:ok, view, _html} = live(login_conn(conn, user), Routes.path("/users/confirm"))
    view |> element("button", "Wrong email? Change it") |> render_click()

    {html, _log} =
      with_log(fn ->
        view
        |> form("#change_email_form", %{"email_change" => %{"email" => new_email}})
        |> render_submit()
      end)

    assert html =~ "The confirmation email could not be sent"
    refute html =~ "sent a confirmation link to #{new_email}"
    # The form stays open for another try.
    assert html =~ "change_email_form"
  end

  test "an organization made independent whose confirmation mail did not go out says so",
       %{conn: conn} do
    Settings.update_setting("enable_organization_accounts", "true")
    {_actor, admin} = F.admin_actor()
    org = F.person(%{account_type: "organization", organization_name: "Independent"})
    manager = F.person()

    {:ok, view, _html} =
      live(log_in_user(conn, admin), Routes.path("/admin/users/view/#{org.uuid}?tab=people"))

    view |> form("#organization-managers-search", %{query: manager.email}) |> render_submit()

    render_click(
      element(
        view,
        "button[phx-click=convert_to_managed][phx-value-person_uuid='#{manager.uuid}']"
      )
    )

    {html, _log} =
      with_log(fn ->
        view
        |> form("#organization-managers-independent", %{
          email: unique_email(),
          password: "NewPassword123!"
        })
        |> render_submit()
      end)

    # The conversion stands; the mail is what failed.
    refute Repo.get!(User, org.uuid).managed_by_members
    assert html =~ "but the confirmation email could not be sent"
  end
end
