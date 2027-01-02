defmodule PhoenixKitWeb.Live.Settings.AuthorizationOAuthMasterSwitchTest do
  @moduledoc """
  Settings → Authorization: the client IDs of the sign-in providers survive the
  master switch. Their fields are in the settings form only while the switch is on, so
  the page has to hold on to an ID the form did not submit: otherwise the field comes
  back empty and is saved empty once the switch is on again.

  Every case goes through the rendered form (`form/3` refuses a field that is not
  there), never through a hand-built event.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @ids %{
    "oauth_google_client_id" => "stored-google-id.apps.googleusercontent.com",
    "oauth_github_client_id" => "stored-github-id",
    "oauth_facebook_app_id" => "stored-facebook-id"
  }
  @secrets %{
    "oauth_google_client_secret" => "stored-google-secret-0123",
    "oauth_github_client_secret" => "stored-github-secret-0123",
    "oauth_facebook_app_secret" => "stored-facebook-secret-0123"
  }
  @switches %{
    "oauth_google_enabled" => "true",
    "oauth_github_enabled" => "true",
    "oauth_facebook_enabled" => "true"
  }
  @stored Map.merge(@ids, @secrets)

  # The settings and the Ueberauth configuration a save writes are global: put both back.
  setup do
    keys = ["oauth_enabled", "qr_login_enabled"] ++ Map.keys(Map.merge(@stored, @switches))
    previous = Map.new(keys, &{&1, Settings.get_setting(&1)})
    ueberauth = Application.get_all_env(:ueberauth)

    on_exit(fn ->
      Enum.each(previous, fn {key, value} -> Settings.update_setting(key, value) end)

      for {key, _} <- Application.get_all_env(:ueberauth),
          do: Application.delete_env(:ueberauth, key)

      Application.put_all_env(ueberauth: ueberauth)
    end)

    store(Map.merge(@stored, @switches))
  end

  defp store(settings) do
    Enum.each(settings, fn {key, value} -> {:ok, _} = Settings.update_setting(key, value) end)
  end

  defp open_page(conn) do
    {admin, _token} = create_admin_user()

    {:ok, view, _html} =
      conn |> log_in_user(admin) |> live(Routes.path("/admin/settings/authorization"))

    view
  end

  defp settings_form(view, params \\ %{}),
    do: form(view, "#authorization_settings_form", %{"settings" => params})

  defp edit(view, params), do: view |> settings_form(params) |> render_change()
  defp master(view, value), do: edit(view, %{"oauth_enabled" => value})

  defp save(view) do
    html = view |> settings_form() |> render_submit()
    assert html =~ "Authorization settings updated successfully"
  end

  # Read past the cache: what counts is the row in the database.
  defp in_database(keys), do: Settings.get_settings_direct(keys)

  defp assert_stored(expected), do: assert(in_database(Map.keys(expected)) == expected)

  defp assert_shown(view, ids) do
    for {key, id} <- ids,
        do: assert(has_element?(view, ~s(input[name="settings[#{key}]"][value="#{id}"])))
  end

  defp input_types(view, key) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(input[name="settings[#{key}]"]))
    |> LazyHTML.attribute("type")
  end

  describe "the master switch is on" do
    setup do: store(%{"oauth_enabled" => "true"})

    test "off, on and saved", %{conn: conn} do
      view = open_page(conn)
      master(view, "false")
      master(view, "true")
      assert_shown(view, @ids)
      save(view)

      assert_stored(@stored)
      assert_stored(@switches)
    end

    test "off and saved, then on and saved", %{conn: conn} do
      view = open_page(conn)
      master(view, "false")
      save(view)
      assert_stored(Map.put(@stored, "oauth_enabled", "false"))

      master(view, "true")
      save(view)
      assert_stored(Map.put(@stored, "oauth_enabled", "true"))
    end

    test "off, another field changed, then on and saved", %{conn: conn} do
      view = open_page(conn)
      master(view, "false")
      edit(view, %{"qr_login_enabled" => "true"})
      master(view, "true")
      save(view)

      assert_stored(@stored)
    end

    test "an ID typed and not yet saved is kept through off and on", %{conn: conn} do
      typed = Map.new(@ids, fn {key, _id} -> {key, "typed-#{key}"} end)

      view = open_page(conn)
      edit(view, typed)
      master(view, "false")
      master(view, "true")
      save(view)

      assert_stored(Map.merge(@stored, typed))
    end

    test "an ID typed with spaces around it is trimmed, also when saved after the switch-off", %{
      conn: conn
    } do
      view = open_page(conn)
      edit(view, %{"oauth_github_client_id" => "  typed-id  "})
      master(view, "false")
      save(view)

      assert_stored(%{"oauth_github_client_id" => "typed-id"})
    end

    test "an ID the administrator emptied stays empty through off and on", %{conn: conn} do
      emptied = Map.new(@ids, fn {key, _id} -> {key, ""} end)

      view = open_page(conn)
      edit(view, emptied)
      master(view, "false")
      master(view, "true")
      save(view)

      assert in_database(Map.keys(@ids)) |> Map.values() |> Enum.all?(&(&1 in [nil, ""]))
      assert_stored(@secrets)
    end

    # The switch-off takes the secret's field off the page, so the half-typed one is not sent.
    test "a half-typed secret does not stop OAuth from being switched off", %{conn: conn} do
      view = open_page(conn)
      edit(view, %{"oauth_google_client_secret" => "abc"})
      master(view, "false")
      save(view)

      assert_stored(Map.put(@ids, "oauth_enabled", "false"))
    end

    test "an ID emptied before the switch-off is saved empty", %{conn: conn} do
      view = open_page(conn)
      edit(view, %{"oauth_github_client_id" => ""})
      master(view, "false")
      save(view)

      assert in_database(["oauth_github_client_id"])["oauth_github_client_id"] in [nil, ""]
      assert_stored(Map.delete(@ids, "oauth_github_client_id"))
    end

    test "an untouched save changes nothing", %{conn: conn} do
      conn |> open_page() |> save()

      assert_stored(@stored)
      assert_stored(@switches)
    end
  end

  describe "the master switch is off when the page is opened" do
    setup do: store(%{"oauth_enabled" => "false"})

    test "on and saved", %{conn: conn} do
      view = open_page(conn)
      master(view, "true")
      assert_shown(view, @ids)
      save(view)

      assert_stored(Map.put(@stored, "oauth_enabled", "true"))
      assert_stored(@switches)
    end

    test "on and saved with every provider off: none is switched on", %{conn: conn} do
      off = Map.new(@switches, fn {key, _} -> {key, "false"} end)
      store(off)

      view = open_page(conn)
      master(view, "true")
      save(view)

      assert_stored(@stored)
      assert_stored(off)
    end

    test "an untouched save changes nothing", %{conn: conn} do
      conn |> open_page() |> save()

      assert_stored(Map.put(@stored, "oauth_enabled", "false"))
      assert_stored(@switches)
    end

    test "another setting saved leaves the credentials and switches alone", %{conn: conn} do
      store(%{"qr_login_enabled" => "false"})
      view = open_page(conn)
      edit(view, %{"qr_login_enabled" => "true"})
      save(view)

      assert_stored(
        Map.merge(@stored, %{"oauth_enabled" => "false", "qr_login_enabled" => "true"})
      )

      assert_stored(@switches)
    end

    test "another setting saved does not put old IDs over newer ones", %{conn: conn} do
      newer = Map.new(@ids, fn {key, _id} -> {key, "newer-#{key}"} end)

      view = open_page(conn)
      store(newer)
      edit(view, %{"qr_login_enabled" => "true"})
      save(view)

      assert_stored(newer)
    end

    # A password field nobody sees could be filled in by the browser, or refuse the save.
    test "no credential field is on the page, and no secret ever is", %{conn: conn} do
      view = open_page(conn)

      for {key, _} <- @stored, do: assert(input_types(view, key) == [])
      for secret <- Map.values(@secrets), do: refute(render(view) =~ secret)

      master(view, "true")

      for {key, _id} <- @ids, do: assert(input_types(view, key) == ["text"])
      for {key, _secret} <- @secrets, do: assert(input_types(view, key) == ["password"])
      for secret <- Map.values(@secrets), do: refute(render(view) =~ secret)
    end
  end
end
