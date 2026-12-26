defmodule PhoenixKit.Integration.Sitemap.SettingsActionsTest do
  @moduledoc """
  The sitemap settings page offers one way to rebuild: "Regenerate All". The
  old "Clear All Sitemaps" button only queued the same rebuild (the published
  sitemap lives in the database and is replaced, never cleared), under a flash
  that said everything had been cleared, so it is gone.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Sitemap.Cache
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/sitemap")

  setup %{conn: conn} do
    Settings.update_boolean_setting("sitemap_enabled", true)
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  test "the page has Regenerate All and no Clear All Sitemaps button", %{conn: conn} do
    {:ok, view, html} = live(conn, @path)

    assert has_element?(view, "button[phx-click='regenerate']")
    refute has_element?(view, "button[phx-click='invalidate_cache']")
    refute html =~ "Clear All Sitemaps"
  end

  test "Regenerate All also clears the in-memory sitemap cache", %{conn: conn} do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    Settings.update_setting("site_url", "https://example.test")
    Cache.init()
    Cache.put(:html_grouped, "stale")

    {:ok, view, _html} = live(conn, @path)
    view |> element("button.btn-ghost[phx-click='regenerate']") |> render_click()

    assert Cache.get(:html_grouped) == :error
  end

  test "a queued build that ends without publishing frees the Regenerate button", %{conn: conn} do
    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    Settings.update_setting("site_url", "https://example.test")
    {:ok, view, _html} = live(conn, @path)
    view |> element("button.btn-ghost[phx-click='regenerate']") |> render_click()
    assert has_element?(view, "button.btn-ghost[phx-click='regenerate'][disabled]")

    # The module is switched off before the job runs: it builds nothing, so
    # neither "generated" nor "failed" is ever sent.
    Settings.update_boolean_setting("sitemap_enabled", false)

    assert :ok =
             SchedulerWorker.perform(%Oban.Job{args: %{"manual" => true, "scheduled" => false}})

    refute has_element?(view, "button.btn-ghost[phx-click='regenerate'][disabled]")
  end
end
