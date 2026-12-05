defmodule PhoenixKitWeb.Live.Settings.OverviewTest do
  @moduledoc """
  The first page of Settings: the sections one viewer can open, the search
  across them, and the ▾ the admin header puts on every settings page.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.{Auth, Permissions, Roles}
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings")

  # The registry is not part of the test supervision tree, and the sections
  # are the menu's: without one there is nothing to list.
  setup do
    refute Process.whereis(PhoenixKit.Dashboard.Registry),
           "a registry is already running - this suite starts its own"

    start_supervised!(PhoenixKit.Dashboard.Registry)
    :sys.get_state(PhoenixKit.Dashboard.Registry)
    :ok
  end

  defp admin_conn(conn) do
    {user, _token} = create_admin_user()
    log_in_user(conn, user)
  end

  # A confirmed user in a custom role holding exactly `keys`.
  defp user_with(keys) do
    {:ok, role} =
      Roles.create_role(%{name: "Settings overview #{System.unique_integer([:positive])}"})

    for key <- keys, do: {:ok, _} = Permissions.grant_permission(role.uuid, key)

    {:ok, user} =
      Auth.register_user(%{
        email: "settings-overview-#{System.unique_integer([:positive])}@example.com",
        password: "TestPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.assign_role(user, role.name)
    Repo.get!(Auth.User, user.uuid)
  end

  defp hrefs(html, selector) do
    html
    |> Floki.parse_document!()
    |> Floki.find(selector)
    |> Enum.flat_map(&Floki.attribute(&1, "href"))
  end

  describe "the sections" do
    test "the page lists every section an admin can open, General among them", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @path)

      assert has_element?(view, "#settings-section-admin_settings_general")
      assert has_element?(view, "#settings-section-admin_settings_users")
      assert has_element?(view, "#settings-section-admin_settings_media")

      assert has_element?(
               view,
               ~s(#settings-section-admin_settings_general a[href$="/admin/settings/general"])
             )

      assert has_element?(
               view,
               ~s(#settings-section-admin_settings_general a[href$="/admin/settings/general?tab=datetime"])
             )

      refute has_element?(view, "#settings-search-results")
    end

    test "a module's settings page is listed under Modules while the module is on", %{conn: conn} do
      {:ok, _} = Crawlers.enable_module()
      {:ok, view, _html} = live(admin_conn(conn), @path)

      assert has_element?(
               view,
               "#settings-module-sections #settings-section-admin_settings_crawlers"
             )

      refute has_element?(
               view,
               "#settings-module-sections #settings-section-admin_settings_users"
             )
    end

    test "a viewer sees only the sections their rights open", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
      user = user_with(["sitemap"])

      {:ok, view, _html} = live(log_in_user(conn, user), @path)

      assert has_element?(view, "#settings-section-admin_settings_sitemap")
      refute has_element?(view, "#settings-section-admin_settings_general")
      refute has_element?(view, "#settings-section-admin_settings_users")
    end

    test "a viewer with no settings section is refused the page", %{conn: conn} do
      user = user_with(["users"])

      assert {:error, {kind, %{to: to}}} = live(log_in_user(conn, user), @path)
      assert kind in [:redirect, :live_redirect]
      refute to =~ "/admin/settings"
    end
  end

  describe "the search" do
    test "typing finds a setting and links to the tab that holds it", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @path)

      html = view |> form("#settings-search-form") |> render_change(%{"q" => "time zone"})
      assert_patched(view, Routes.path("/admin/settings?q=time+zone"))

      assert [first | _] = hrefs(html, "#settings-search-results a")
      assert first =~ "/admin/settings/general?tab=datetime"
      refute has_element?(view, "#settings-sections")
    end

    test "the query is kept in the URL, so a link or a refresh shows the results", %{conn: conn} do
      {:ok, view, html} = live(admin_conn(conn), Routes.path("/admin/settings?q=smtp"))

      assert has_element?(view, ~s(#settings-search[value="smtp"]))
      assert Enum.any?(hrefs(html, "#settings-search-results a"), &(&1 =~ "email-sending"))
    end

    test "a query nothing answers says so and keeps the sections", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), Routes.path("/admin/settings?q=xyzzyplugh"))

      assert has_element?(view, "#settings-search-empty")
      assert has_element?(view, "#settings-section-admin_settings_general")
    end

    test "Enter opens the first result", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @path)

      view |> form("#settings-search-form") |> render_submit(%{"q" => "time zone"})

      assert_redirect(view, Routes.path("/admin/settings/general?tab=datetime"))
    end

    test "a result never points at a section the viewer cannot open", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
      user = user_with(["sitemap"])

      {:ok, _view, html} = live(log_in_user(conn, user), Routes.path("/admin/settings?q=time"))

      refute Enum.any?(hrefs(html, "#settings-search-results a"), &(&1 =~ "/general"))
    end

    test "a query far too long is cut, not an error", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @path)

      render_change(view, "search", %{"q" => String.duplicate("a", 5_000)})

      assert_patched(view, Routes.path("/admin/settings?q=" <> String.duplicate("a", 100)))
      assert has_element?(view, "#settings-search-empty")
    end
  end

  describe "General, which used to be served here" do
    test "is at /admin/settings/general", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), Routes.path("/admin/settings/general"))
      assert has_element?(view, "#settings_form")
    end

    test "an old link to one of its tabs is sent on", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(admin_conn(conn), Routes.path("/admin/settings?tab=datetime"))

      assert to == Routes.path("/admin/settings/general?tab=datetime")
    end

    test "only a tab id is carried over", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(admin_conn(conn), Routes.path("/admin/settings?tab=//evil.example"))

      assert to == Routes.path("/admin/settings/general")
    end
  end

  describe "the ▾ of the header trail" do
    test "a settings page offers the other sections beside its name", %{conn: conn} do
      {:ok, _view, html} = live(admin_conn(conn), Routes.path("/admin/settings/users"))

      links = hrefs(html, "#pk-title-switcher-list a")
      assert Enum.any?(links, &String.ends_with?(&1, "/admin/settings/general"))
      assert Enum.any?(links, &String.ends_with?(&1, "/admin/settings/organization"))

      assert [current] =
               html
               |> Floki.parse_document!()
               |> Floki.find(~s(#pk-title-switcher-list a[aria-current="page"]))

      assert Floki.attribute(current, "href")
             |> hd()
             |> String.ends_with?("/admin/settings/users")
    end

    test "on a page under a section the ▾ sits on the section's crumb", %{conn: conn} do
      {:ok, _view, html} =
        live(admin_conn(conn), Routes.path("/admin/settings/email-sending/preview"))

      assert hrefs(html, "#pk-crumb-switcher-0-list a") != []
      assert hrefs(html, "#pk-title-switcher-list a") == []
    end

    test "the overview itself and a page outside Settings have none", %{conn: conn} do
      conn = admin_conn(conn)

      {:ok, _view, html} = live(conn, @path)
      assert hrefs(html, "#pk-title-switcher-list a") == []

      {:ok, _view, html} = live(conn, Routes.path("/admin/users"))
      assert hrefs(html, "#pk-title-switcher-list a") == []
    end
  end
end
