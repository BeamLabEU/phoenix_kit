defmodule PhoenixKitWeb.Live.Settings.AuthorizationMagicLinkRegistrationTest do
  @moduledoc """
  "Enable Magic Link for registration" is locked while registration is closed.
  Saving the page then must not touch the stored value: it is what the site
  goes back to when registration is opened again.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @key "magic_link_registration_enabled"
  @checkbox ~s(input[type="checkbox"][name="settings[#{@key}]"])

  defp open_page(conn) do
    {admin, _token} = create_admin_user()

    {:ok, view, _html} =
      conn |> log_in_user(admin) |> live(Routes.path("/admin/settings/authorization"))

    view
  end

  defp settings_form(view, params),
    do: form(view, "#authorization_settings_form", %{"settings" => params})

  # The page's settings are global: put back what each test moved, so another
  # module reading them cannot flake by run order.
  setup do
    keys = ["allow_registration", @key, "qr_login_enabled"]
    previous = Map.new(keys, &{&1, Settings.get_setting(&1)})

    on_exit(fn ->
      Enum.each(previous, fn {key, value} -> Settings.update_setting(key, value) end)
    end)

    :ok
  end

  describe "with registration closed" do
    setup do
      {:ok, _} = Settings.update_setting("allow_registration", "false")
      :ok
    end

    test "saving another field keeps the stored value, on or off", %{conn: conn} do
      for stored <- ["true", "false"] do
        {:ok, _} = Settings.update_setting(@key, stored)
        view = open_page(conn)

        view |> settings_form(%{"qr_login_enabled" => "true"}) |> render_submit()

        assert Settings.get_setting("qr_login_enabled") == "true"
        assert Settings.get_setting(@key) == stored
      end
    end

    test "a change of another field before the save keeps it too", %{conn: conn} do
      {:ok, _} = Settings.update_setting(@key, "true")
      view = open_page(conn)

      view |> settings_form(%{"qr_login_enabled" => "true"}) |> render_change()
      assert has_element?(view, @checkbox <> "[checked]")

      view |> settings_form(%{"qr_login_enabled" => "true"}) |> render_submit()
      assert Settings.get_setting(@key) == "true"
      assert has_element?(view, @checkbox <> "[checked]")
    end

    # `disabled`, not only `pointer-events-none`: that class stops the mouse
    # and leaves the box in the tab order, where Space still toggles it.
    test "the box shows the stored value and takes no input, from the keyboard either",
         %{conn: conn} do
      {:ok, _} = Settings.update_setting(@key, "true")
      view = open_page(conn)

      assert has_element?(view, @checkbox <> "[checked][disabled]")
      assert render(view) =~ "(registration disabled)"
    end
  end

  test "with registration open it is switched off and on as before", %{conn: conn} do
    {:ok, _} = Settings.update_setting("allow_registration", "true")
    {:ok, _} = Settings.update_setting(@key, "true")
    view = open_page(conn)

    refute has_element?(view, @checkbox <> "[disabled]")

    view |> settings_form(%{@key => "false"}) |> render_submit()
    assert Settings.get_setting(@key) == "false"
    refute has_element?(view, @checkbox <> "[checked]")

    view |> settings_form(%{@key => "true"}) |> render_submit()
    assert Settings.get_setting(@key) == "true"
  end
end
