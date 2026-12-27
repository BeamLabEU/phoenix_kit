defmodule PhoenixKit.Integration.Sitemap.SettingsAdvancedTest do
  @moduledoc """
  The sitemap settings page is read-only: the sitemap has moved to
  `phoenix_kit_seo`, and core's frozen copy keeps building and serving with
  the settings a site already has.

  The page shows the notice, the current settings with every control
  disabled, and links to the files. Every event that would change a setting
  is refused server-side, whatever a client sends, and leaves the setting as
  it was. "Regenerate" (the same job the daily schedule queues) stays.

  Exercises the actual LiveView, so it needs a database — uses
  `PhoenixKitWeb.ConnCase`.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Sitemap.Web.Settings, as: SitemapSettings
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/sitemap")
  @moved "The sitemap has moved to the SEO module"

  setup %{conn: conn} do
    # The sitemap module defaults to DISABLED (`sitemap_enabled` = false); the
    # settings LV's admin gate blocks disabled modules for everyone, so enable it
    # or `live/2` mount is denied (and the deny's put_flash crashes the test conn).
    {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
    {:ok, _} = Settings.update_boolean_setting("sitemap_schedule_enabled", true)
    {:ok, _} = Settings.update_setting("sitemap_schedule_interval_hours", "24")
    {:ok, _} = Settings.update_setting("sitemap_html_style", "table")
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  test "shows the notice, the links to the files and the settings disabled", %{conn: conn} do
    {:ok, view, html} = live(conn, @path)

    assert html =~ @moved
    assert html =~ "phoenix_kit_seo"

    assert has_element?(
             view,
             "#sitemap-moved-notice a[href='#{Routes.path("/sitemap.xml", locale: :none)}']"
           )

    assert has_element?(
             view,
             "#sitemap-moved-notice a[href='#{Routes.path("/sitemap.html", locale: :none)}']"
           )

    assert has_element?(view, "fieldset#sitemap-settings-frozen[disabled]")
    assert has_element?(view, "fieldset[disabled] input[phx-click='toggle_sitemap']")
    # The current settings are still shown, inside the disabled fieldset.
    assert has_element?(view, "#sitemap-settings-frozen form[phx-submit='save_exclude_patterns']")
  end

  @events [
    {"toggle_sitemap", %{}},
    {"toggle_schedule", %{}},
    {"toggle_html", %{}},
    {"toggle_registration", %{}},
    {"toggle_publishing_split", %{}},
    {"toggle_source", %{"source" => "router_discovery"}},
    {"toggle_source", %{"source" => "static"}},
    {"update_style", %{"style" => "minimal"}},
    {"update_interval", %{"interval" => "6"}},
    {"invalidate_cache", %{}},
    {"preview", %{"type" => "xml"}},
    {"save_exclude_patterns", %{"patterns" => "^/admin"}},
    {"save_protected_pipelines", %{"pipelines" => "member_only"}},
    {"save_custom_urls", %{"json" => ~s([{"path": "/about"}])}},
    {"save_static_routes", %{"json" => ~s([{"path": "/"}])}},
    {"toggle_extension_setting", %{"key" => "sitemap_include_entities"}},
    {"save_extension_setting", %{"key" => "sitemap_include_entities", "value" => "false"}}
  ]

  test "every event that would change a setting is refused and changes nothing",
       %{conn: conn} do
    before = snapshot()

    for {event, params} <- @events do
      # A fresh page per event, so each refusal is its own flash.
      {:ok, view, _html} = live(conn, @path)
      refute has_element?(view, "#flash-error")

      render_hook(view, event, params)

      assert has_element?(view, "#flash-error", @moved), "#{event} was not refused"
      assert snapshot() == before, "#{event} changed a setting"
    end

    # Each event the page knows that changes something is in the refused list.
    assert Enum.sort(Enum.uniq(Enum.map(@events, &elem(&1, 0)))) ==
             Enum.sort(SitemapSettings.frozen_events())
  end

  test "Regenerate stays: its button is outside the disabled settings and not refused",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @path)

    # It queues the same build the daily schedule runs (an Oban job, which this
    # suite does not run), with the current settings.
    refute "regenerate" in SitemapSettings.frozen_events()
    assert has_element?(view, "button[phx-click='regenerate']")
    refute has_element?(view, "fieldset[disabled] button[phx-click='regenerate']")
  end

  defp snapshot do
    keys = ~w(sitemap_enabled sitemap_schedule_enabled sitemap_schedule_interval_hours
              sitemap_html_enabled sitemap_html_style sitemap_include_registration
              sitemap_publishing_split_by_group sitemap_router_discovery_enabled
              sitemap_include_static sitemap_router_discovery_exclude_patterns
              sitemap_protected_pipelines sitemap_custom_urls sitemap_static_routes
              sitemap_include_entities)

    Map.new(keys, &{&1, Settings.get_setting(&1)})
  end
end
