defmodule PhoenixKitWeb.Live.Settings.OfflineModeSettingTest do
  @moduledoc """
  The offline mode switch on Settings → General → Features
  (`PhoenixKit.Offline.setting_key/0`): off on a fresh site, saved by the
  page's form, and read by both parts of offline mode.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Offline
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes

  setup %{conn: conn} do
    saved =
      for key <- [:offline, :offline_annotations],
          do: {key, Application.fetch_env(:phoenix_kit, key)}

    Application.delete_env(:phoenix_kit, :offline)
    Application.delete_env(:phoenix_kit, :offline_annotations)

    on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:phoenix_kit, key, value)
        {key, :error} -> Application.delete_env(:phoenix_kit, key)
      end)
    end)

    {admin, _token} = create_admin_user()
    %{conn: log_in_user(conn, admin), admin: admin}
  end

  # Posts the form as rendered (its hidden fields and checkboxes included),
  # with `offline_mode_enabled` set when given.
  defp save(lv, mode \\ nil, extra \\ %{}) do
    changes = if mode, do: %{"offline_mode_enabled" => mode}, else: %{}
    lv |> form("#settings_form", %{"settings" => Map.merge(changes, extra)}) |> render_submit()
  end

  test "off by default; turning it on saves the setting and turns on both parts", %{conn: conn} do
    {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/general?tab=features"))

    assert has_element?(
             lv,
             ~s(#offline-mode-setting input[name="settings[offline_mode_enabled]"])
           )

    refute has_element?(lv, ~s(#offline-mode-setting input[type="checkbox"][checked]))
    refute Offline.mode_enabled?()

    save(lv, "true")

    assert Settings.get_setting(Offline.setting_key()) == "true"
    assert Offline.enabled?()
    assert Offline.available?()

    save(lv, "false")

    assert Settings.get_setting(Offline.setting_key()) == "false"
    refute Offline.enabled?()
    refute Offline.available?()
  end

  test "a site that turned a part on in config shows it on, and a save keeps it", %{conn: conn} do
    Application.put_env(:phoenix_kit, :offline_annotations, true)

    {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/general?tab=features"))
    assert has_element?(lv, ~s(#offline-mode-setting input[type="checkbox"][checked]))

    save(lv)

    assert Settings.get_setting(Offline.setting_key()) == "true"
    assert Offline.enabled?()
  end

  test "limited to roles: only people acting in a chosen role get it", %{conn: conn, admin: admin} do
    {:ok, plain} =
      Auth.register_user(%{
        email: "plain_#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    {:ok, lv, _html} = live(conn, Routes.path("/admin/settings/general?tab=features"))

    # Everyone by default.
    save(lv, "true")
    assert Settings.get_setting(Offline.roles_setting_key()) == ":all"
    assert Offline.allowed_user?(admin)
    assert Offline.allowed_user?(plain)

    save(lv, "true", %{
      "offline_mode_audience" => "roles",
      "offline_mode_role_names" => ["", "Admin"]
    })

    assert Settings.get_setting(Offline.roles_setting_key()) == "Admin"
    assert Offline.allowed_user?(admin)
    refute Offline.allowed_user?(plain)
    assert has_element?(lv, ~s(#offline-mode-audience input[value="Admin"][checked]))

    # Unticking every role is nobody, not everyone.
    save(lv, "true", %{"offline_mode_audience" => "roles", "offline_mode_role_names" => [""]})
    assert Settings.get_setting(Offline.roles_setting_key()) == ":none"
    refute Offline.allowed_user?(admin)
    assert render(lv) =~ "nobody gets offline mode"

    save(lv, "true", %{"offline_mode_audience" => "all"})
    assert Settings.get_setting(Offline.roles_setting_key()) == ":all"
    assert Offline.allowed_user?(plain)
  end
end
