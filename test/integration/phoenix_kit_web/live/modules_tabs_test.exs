defmodule PhoenixKitWeb.Live.ModulesTabsTest do
  @moduledoc """
  Pins the Installed/Available tabs of the admin Modules page
  (`/admin/modules`), the All/Enabled/Disabled filter of its Installed tab, and
  that a module switched under a filter keeps its card in place. Also that
  Storage and Notifications no longer render as cards there — both are core
  capabilities configured entirely from their own Settings pages, not real
  install/uninstall toggles (see their moduledocs).
  Languages and Jobs are core too: Languages' multi-language switch is on
  Settings → Languages, so it has no card either.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Admin.Events
  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Utils.Routes

  @modules_path Routes.path("/admin/modules")
  @crawlers_description "Control how search engines and AI bots crawl and index this site"

  setup do
    on_exit(fn -> Crawlers.disable_module() end)
    :ok
  end

  defp log_in_admin(conn) do
    {user, _token} = create_admin_user()

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Phoenix.Controller.fetch_flash()
    |> log_in_user(user)
  end

  defp mount_as_admin(conn), do: open_page(conn, "")

  defp open_page(conn, query) do
    {:ok, view, html} = live(log_in_admin(conn), @modules_path <> query)
    {view, html}
  end

  defp show(view, filter) do
    view |> element(~s(#modules-show-filter a[data-show="#{filter}"])) |> render_click()
  end

  defp toggle_crawlers(view), do: render_click(view, "toggle_module", %{"key" => "crawlers"})

  describe "tabs" do
    test "there are two: Installed and Available", %{conn: conn} do
      {view, html} = mount_as_admin(conn)

      assert has_element?(view, ~s([role="tablist"] a[role="tab"]), "Installed")
      assert has_element?(view, ~s([role="tablist"] a[role="tab"]), "Available")
      refute html =~ "Not Installed"
      refute has_element?(view, ~s([role="tablist"] [role="tab"]), "Active")
      refute has_element?(view, ~s([role="tablist"] [role="tab"]), "Disabled")
    end

    test "Installed lists a module whether it is on or off", %{conn: conn} do
      refute Crawlers.module_enabled?()
      {view, html} = mount_as_admin(conn)

      # The default view. A module that was just installed is switched off, and
      # this is where its card has to be.
      assert html =~ @crawlers_description
      assert has_element?(view, "#module-card-crawlers .badge", "Disabled")

      Crawlers.enable_module()
      {view, html} = mount_as_admin(conn)
      assert html =~ @crawlers_description
      assert has_element?(view, "#module-card-crawlers .badge", "Enabled")
    end

    test "Available holds no module card and no filter", %{conn: conn} do
      {view, html} = open_page(conn, "?tab=available")

      assert has_element?(view, "#modules-available")
      refute has_element?(view, "#modules-installed")
      refute has_element?(view, "#modules-show-filter")
      refute html =~ @crawlers_description
    end

    test "the tab is in the URL: a click patches, the page is not remounted", %{conn: conn} do
      {view, _html} = mount_as_admin(conn)

      view |> element(~s([role="tablist"] a), "Available") |> render_click()
      assert_patch(view, @modules_path <> "?tab=available")
      assert has_element?(view, "#modules-available")

      view |> element(~s([role="tablist"] a), "Installed") |> render_click()
      assert_patch(view, @modules_path)
      assert has_element?(view, "#modules-installed")
    end
  end

  describe "the filter of the Installed tab" do
    test "Enabled and Disabled narrow the list; All shows every module", %{conn: conn} do
      refute Crawlers.module_enabled?()
      {view, _html} = mount_as_admin(conn)

      refute show(view, "enabled") =~ @crawlers_description
      assert_patch(view, @modules_path <> "?show=enabled")

      assert show(view, "disabled") =~ @crawlers_description
      assert_patch(view, @modules_path <> "?show=disabled")

      assert show(view, "all") =~ @crawlers_description
      assert_patch(view, @modules_path)
    end

    test "the selected filter is marked, and it is read from the URL", %{conn: conn} do
      {view, _html} = open_page(conn, "?show=disabled")

      assert has_element?(view, ~s(#modules-show-filter a[data-show="disabled"][aria-current]))
      refute has_element?(view, ~s(#modules-show-filter a[data-show="all"][aria-current]))
    end

    test "an unknown filter or tab is the default view", %{conn: conn} do
      Crawlers.disable_module()

      for query <- ["?show=nonsense", "?tab=nonsense"] do
        {view, html} = open_page(conn, query)
        assert html =~ @crawlers_description
        assert has_element?(view, ~s(#modules-show-filter a[data-show="all"][aria-current]))
      end
    end

    test "the counts follow a switch", %{conn: conn} do
      refute Crawlers.module_enabled?()
      {view, _html} = mount_as_admin(conn)

      count = fn filter ->
        view
        |> element(~s(#modules-show-filter a[data-show="#{filter}"] .badge))
        |> render()
        |> then(&Regex.run(~r/>\s*(\d+)\s*</, &1))
        |> List.last()
        |> String.to_integer()
      end

      {all, enabled, disabled} = {count.("all"), count.("enabled"), count.("disabled")}
      assert all == enabled + disabled

      toggle_crawlers(view)

      assert count.("all") == all
      assert count.("enabled") == enabled + 1
      assert count.("disabled") == disabled - 1
    end
  end

  # The complaint this page was rebuilt for: a module enabled on the Disabled
  # tab left the list at once, with its Configure button.
  describe "a module switched under a filter" do
    test "keeps its card, with the new state, until the filter changes", %{conn: conn} do
      refute Crawlers.module_enabled?()
      {view, html} = open_page(conn, "?show=disabled")
      assert html =~ @crawlers_description

      html = toggle_crawlers(view)
      assert Crawlers.module_enabled?()

      # Still listed under Disabled, now on, with what an enabled card offers.
      assert html =~ @crawlers_description
      assert has_element?(view, "#module-card-crawlers .badge", "Enabled")
      assert has_element?(view, "#module-card-crawlers a", "Configure")

      # Switched back by mistake or on purpose: it is still there.
      assert toggle_crawlers(view) =~ @crawlers_description
      refute Crawlers.module_enabled?()
      toggle_crawlers(view)

      # A new view puts it where the filter says.
      assert show(view, "enabled") =~ @crawlers_description
      refute show(view, "disabled") =~ @crawlers_description
    end

    test "the same holds the other way, under Enabled", %{conn: conn} do
      Crawlers.enable_module()
      {view, _html} = open_page(conn, "?show=enabled")

      html = toggle_crawlers(view)
      refute Crawlers.module_enabled?()
      assert html =~ @crawlers_description
      assert has_element?(view, "#module-card-crawlers .badge", "Disabled")

      refute show(view, "enabled") =~ @crawlers_description
    end

    test "a kept card is not announced as an empty list", %{conn: conn} do
      Crawlers.enable_module()
      {view, _html} = open_page(conn, "?show=enabled")
      toggle_crawlers(view)

      refute has_element?(view, "#modules-filter-empty")
    end

    test "a switch made elsewhere follows the filter at once", %{conn: conn} do
      refute Crawlers.module_enabled?()
      {view, html} = open_page(conn, "?show=disabled")
      assert html =~ @crawlers_description

      Crawlers.enable_module()
      Events.broadcast_module_enabled("crawlers")

      refute render(view) =~ @crawlers_description
    end
  end

  describe "links from before the two tabs" do
    test "tab=disabled is the Disabled filter", %{conn: conn} do
      Crawlers.disable_module()
      {view, html} = open_page(conn, "?tab=disabled")

      assert html =~ @crawlers_description
      assert has_element?(view, ~s(#modules-show-filter a[data-show="disabled"][aria-current]))
    end

    test "tab=active is the Enabled filter", %{conn: conn} do
      Crawlers.disable_module()
      {view, html} = open_page(conn, "?tab=active")

      refute html =~ @crawlers_description
      assert has_element?(view, ~s(#modules-show-filter a[data-show="enabled"][aria-current]))
    end

    test "tab=not_installed is the Available tab", %{conn: conn} do
      {view, _html} = open_page(conn, "?tab=not_installed")
      assert has_element?(view, "#modules-available")
    end
  end

  describe "a disabled module's own page" do
    test "redirects to the disabled modules and names the module, with the reason", %{
      conn: conn
    } do
      Crawlers.disable_module()

      assert {:error, {:redirect, %{to: to, flash: flash}}} =
               live(log_in_admin(conn), Routes.path("/admin/settings/crawlers"))

      assert to =~ "/admin/modules?"

      assert URI.decode_query(URI.parse(to).query) == %{
               "show" => "disabled",
               "module" => "crawlers"
             }

      # The admin on_mount hook answers before the page's own guard does.
      assert flash["error"] == "Crawlers module is not enabled"
    end

    test "the page marks that module's card and no other", %{conn: conn} do
      Crawlers.disable_module()
      {view, _html} = open_page(conn, "?show=disabled&module=crawlers")

      assert has_element?(view, "#module-card-crawlers[data-highlight]")
      assert has_element?(view, "#module-card-crawlers input[type=checkbox][phx-mounted]")
      refute has_element?(view, "#module-card-sitemap[data-highlight]")

      # The mark belongs to the visit: changing the view drops it.
      show(view, "all")
      refute has_element?(view, "#module-card-crawlers[data-highlight]")
    end

    test "an unknown module marks nothing", %{conn: conn} do
      {view, _html} = open_page(conn, "?module=no_such_module")
      refute has_element?(view, "[data-highlight]")
    end
  end

  test "Languages is not a module card: its switch is on its own settings page", %{conn: conn} do
    {_view, html} = mount_as_admin(conn)

    refute html =~ "Manage language module and translations"
  end

  test "Storage and Notifications no longer render as module cards", %{conn: conn} do
    {_view, html} = mount_as_admin(conn)

    refute html =~ "Always Enabled"
    refute html =~ "Per-user in-app notifications driven by the activity log"
  end
end
