defmodule PhoenixKitWeb.Live.SettingsResetTest do
  @moduledoc """
  S007 follow-up: the General settings page's "Reset to Defaults" button used
  to call `Settings.update_settings(Settings.get_defaults())` with the FULL
  defaults map — including the 5 restricted OAuth/AWS keys this page
  otherwise never loads or renders. Since `update_settings/1` writes every
  key it's handed, clicking Reset silently wiped live OAuth client secrets
  and AWS credentials, even though the confirm dialog only promises to
  replace "title, logo, formats and feature toggles".
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  test "reset_to_defaults does not touch OAuth secrets or AWS credentials", %{conn: conn} do
    {:ok, _} = Settings.update_setting("oauth_google_client_secret", "GOCSPX-live-secret")
    {:ok, _} = Settings.update_setting("aws_secret_access_key", "live-aws-secret")
    {:ok, _} = Settings.update_setting("project_title", "Custom Title")

    {admin, _token} = create_admin_user()
    conn = log_in_user(conn, admin)

    {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/general"))

    lv |> element("button[phx-click=reset_to_defaults]") |> render_click()

    assert Settings.get_setting("oauth_google_client_secret") == "GOCSPX-live-secret"
    assert Settings.get_setting("aws_secret_access_key") == "live-aws-secret"
    assert Settings.get_setting("project_title") == "PhoenixKit"
  end

  test "reset leaves the Authorization and Users pages' keys alone", %{conn: conn} do
    on_exit(fn ->
      Settings.update_setting("oauth_google_enabled", "false")
      Settings.update_setting("allow_registration", "true")
      Settings.update_setting("login_attempt_prune_enabled", "false")
    end)

    {:ok, _} = Settings.update_setting("oauth_google_enabled", "true")
    {:ok, _} = Settings.update_setting("allow_registration", "false")
    {:ok, _} = Settings.update_setting("login_attempt_prune_enabled", "true")
    {:ok, _} = Settings.update_setting("time_format", "h:i A")

    {admin, _token} = create_admin_user()
    {:ok, lv, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/general"))

    assert has_element?(lv, ~s(button[phx-click=reset_to_defaults][data-confirm*="this page"]))
    lv |> element("button[phx-click=reset_to_defaults]") |> render_click()

    assert Settings.get_setting("oauth_google_enabled") == "true"
    assert Settings.get_setting("allow_registration") == "false"
    assert Settings.get_setting("login_attempt_prune_enabled") == "true"
    assert Settings.get_setting("time_format") == Settings.get_defaults()["time_format"]
  end

  # The reset list is the page's own fields: every setting the form edits
  # (the radio and role boxes post as `offline_mode_roles`), less the Users
  # page's keys it only carries as hidden fields.
  test "the reset keys are exactly the settings General's form edits", %{conn: conn} do
    {admin, _token} = create_admin_user()
    {:ok, _lv, html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/general"))

    users_keys = ~w(allow_registration new_user_default_role new_user_default_status
                    track_registration_geolocation)

    form_keys =
      ~r/name="settings\[([a-z_]+)\]/
      |> Regex.scan(html, capture: :all_but_first)
      |> List.flatten()
      |> Enum.map(fn
        k when k in ~w(offline_mode_audience offline_mode_role_names) -> "offline_mode_roles"
        k -> k
      end)
      |> MapSet.new()
      |> MapSet.difference(MapSet.new(users_keys))

    assert form_keys == MapSet.new(PhoenixKitWeb.Live.Settings.reset_keys())
  end

  # `notification_default_link` has no entry in `get_defaults/0` (an empty value
  # means "not clickable" and must not be written back as a default), so the page
  # has to read and reset it by itself.
  test "a saved notification link is shown on opening the page and survives an unrelated save",
       %{conn: conn} do
    on_exit(fn -> Settings.update_setting("notification_default_link", "/admin") end)
    {admin, _token} = create_admin_user()
    conn = log_in_user(conn, admin)

    for link <- ["/admin/activity", ""] do
      {:ok, _} = Settings.update_setting("notification_default_link", link)
      {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/general"))

      lv
      |> form("form[phx-submit=save_settings]", %{"settings" => %{"time_format" => "h:i A"}})
      |> render_submit()

      assert Settings.get_setting("notification_default_link", "/admin") == link
    end
  end

  test "clearing the notification link on a site that never saved one is kept", %{conn: conn} do
    {admin, _token} = create_admin_user()
    {:ok, lv, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/general"))

    lv
    |> form("form[phx-submit=save_settings]", %{
      "settings" => %{"notification_default_link" => ""}
    })
    |> render_submit()

    assert Settings.get_setting("notification_default_link", "/admin") == ""
  end

  test "reset puts the notification link back to /admin", %{conn: conn} do
    on_exit(fn -> Settings.update_setting("notification_default_link", "/admin") end)
    {:ok, _} = Settings.update_setting("notification_default_link", "/admin/activity")
    {admin, _token} = create_admin_user()
    {:ok, lv, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/general"))

    lv |> element("button[phx-click=reset_to_defaults]") |> render_click()

    assert Settings.get_setting("notification_default_link") == "/admin"
  end

  test "reset keeps a Users page setting changed after this page was opened", %{conn: conn} do
    on_exit(fn -> Settings.update_setting("allow_registration", "true") end)
    {:ok, _} = Settings.update_setting("allow_registration", "true")
    {admin, _token} = create_admin_user()
    {:ok, lv, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/general"))

    {:ok, _} = Settings.update_setting("allow_registration", "false")
    lv |> element("button[phx-click=reset_to_defaults]") |> render_click()

    assert Settings.get_setting("allow_registration") == "false"
  end
end
