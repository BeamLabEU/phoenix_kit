defmodule PhoenixKitWeb.Live.AdminChromeQueryBudgetTest do
  @moduledoc """
  The admin chrome (header, sidebar, bell, account menu) runs no database
  query when a page re-renders.

  A page's events re-render the admin layout around it: the layout is handed
  the page's `@inner_content`, which changes on every render. An editor
  re-renders on every keystroke, and every other editor of the same post on
  every caret move, so a settings read in the chrome is a round trip per
  keystroke per open page (measured in Publishing's live editing: 1,761 of
  2,536 queries were the chrome's settings reads). The chrome reads its
  settings through the settings cache; a change still shows, because a write
  drops the cached key.

  The settings cache, the approvals menu cache and the dashboard registry are
  started here, as core's
  supervisor starts them in production; the rest of the suite runs without
  them.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.API.Approvals.MenuCache
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Utils.Routes

  @event [:phoenix_kit, :test, :repo, :query]

  setup %{conn: conn} do
    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :settings})

    start_supervised!(
      Supervisor.child_spec({PhoenixKit.Cache, name: MenuCache.cache_name()},
        id: :approvals_menu_cache
      )
    )

    start_supervised!(MenuCache)

    unless Process.whereis(PhoenixKit.Dashboard.Registry) do
      start_supervised!(PhoenixKit.Dashboard.Registry)
      :sys.get_state(PhoenixKit.Dashboard.Registry)
    end

    owner = Auth.get_user_by_email("seed-owner@phoenixkit.test")
    %{conn: log_in_user(conn, owner)}
  end

  # Every query any process runs while `fun` runs (the LiveView process
  # renders, not the test process).
  defp collect(fun) do
    collector = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        {__MODULE__, ref},
        @event,
        fn _event, _measurements, metadata, _config ->
          send(collector, {ref, %{source: metadata[:source], params: metadata[:params]}})
        end,
        nil
      )

    try do
      result = fun.()
      {result, drain(ref, [])}
    after
      :telemetry.detach({__MODULE__, ref})
    end
  end

  defp drain(ref, acc) do
    receive do
      {^ref, query} -> drain(ref, [query | acc])
    after
      50 -> Enum.reverse(acc)
    end
  end

  defp summary(queries) do
    queries
    |> Enum.frequencies_by(fn q -> "#{q.source || "-"} #{inspect(q.params)}" end)
    |> Enum.map_join("\n", fn {line, n} -> "  #{n}x #{line}" end)
  end

  defp bump_queries(view, times) do
    {_, queries} =
      collect(fn ->
        for _ <- 1..times, do: render_click(view, "bump", %{})
      end)

    queries
  end

  describe "a plugin page in the admin layout" do
    @path "/admin/__test/admin-render-probe"

    test "re-renders without a query", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path(@path))
      # The first event fills whatever the mount left cold.
      render_click(view, "bump", %{})

      queries = bump_queries(view, 5)
      assert render(view) =~ "count 6"
      assert queries == [], "5 re-renders ran #{length(queries)} queries:\n#{summary(queries)}"
    end

    test "a settings change still reaches the chrome", %{conn: conn} do
      {:ok, view, _html} = live(conn, Routes.path(@path))
      render_click(view, "bump", %{})

      {:ok, _} = Settings.update_setting("project_title", "Chrome Probe Title")
      html = render_click(view, "bump", %{})
      assert html =~ "Chrome Probe Title"

      {:ok, _} = Settings.update_setting("project_title", "Chrome Probe Renamed")
      html = render_click(view, "bump", %{})
      assert html =~ "Chrome Probe Renamed"
      refute html =~ "Chrome Probe Title"
    end
  end
end
