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

  The approvals entry of the menu and its badge are drawn only while a key
  asks for approvals (`Approvals.in_use?/0`); the `:approvals` tests make that
  true, with a pending approval, so their reads (through
  `Approvals.MenuCache`) are inside the budget too.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.API.Approvals
  alias PhoenixKit.API.Approvals.MenuCache
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.ApiFlowHarness
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes

  @event [:phoenix_kit, :test, :repo, :query]

  setup %{conn: conn} = context do
    # The API flow harness starts the cache registry itself.
    if context[:approvals],
      do: ApiFlowHarness.setup_flow(),
      else: start_supervised!({PhoenixKit.Cache.Registry, []})

    # Its own child id: the API harness starts another `PhoenixKit.Cache`.
    start_supervised!(
      Supervisor.child_spec({PhoenixKit.Cache, name: :settings}, id: :settings_cache)
    )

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

  describe "with approvals in use" do
    @path "/admin/__test/admin-render-probe"

    @tag :approvals
    test "the approvals entry and its badge re-render without a query", %{conn: conn} do
      # A key that needs approval, and one approval waiting for a decision.
      agent = ApiFlowHarness.agent()

      {:ok, _row, :created} =
        ApiFlowHarness.queue(agent, "flowkit.delete_items", %{"ids" => ["a"]})

      assert Approvals.in_use?()
      owner = Auth.get_user_by_email("seed-owner@phoenixkit.test")
      assert Approvals.pending_count(Scope.for_user(owner)) == 1

      {:ok, view, _html} = live(conn, Routes.path(@path))
      render_click(view, "bump", %{})

      # The chrome draws the entry, with its count, on every render below.
      approvals = ~s(a[href="#{Routes.path("/admin/approvals")}"])
      assert has_element?(view, approvals)
      assert view |> element(approvals) |> render() =~ ~r/>\s*1\s*</

      queries = bump_queries(view, 5)
      assert render(view) =~ "count 6"
      assert queries == [], "5 re-renders ran #{length(queries)} queries:\n#{summary(queries)}"
    end
  end
end
