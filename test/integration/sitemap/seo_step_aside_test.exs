defmodule PhoenixKit.Integration.Sitemap.FakeSEO.Controller do
  @moduledoc false
  use PhoenixKitWeb, :controller

  for action <- [
        :xml,
        :html,
        :module_sitemap,
        :xsl_stylesheet,
        :xsl_index_stylesheet,
        :indexnow_key
      ] do
    def unquote(action)(conn, _params), do: send_resp(conn, 200, "seo:#{unquote(action)}")
  end
end

defmodule PhoenixKit.Integration.Sitemap.FakeSEO do
  @moduledoc false
  # Stands in for `PhoenixKitSEO`: the four functions core calls when the SEO
  # module is installed. Each reports to the test process.

  def sitemap_controller, do: PhoenixKit.Integration.Sitemap.FakeSEO.Controller

  def sitemap_rebuild do
    report(:seo_rebuild)
    :ok
  end

  def sitemap_perform(%Oban.Job{args: args}) do
    report({:seo_perform, args})
    :ok
  end

  def sitemap_doctor_findings(prefix) do
    [{:info, "Published 3 URLs (#{prefix})."}, {:warn, "The last build failed."}, :ignored]
  end

  defp report(message) do
    case Application.get_env(:phoenix_kit, :fake_seo_test_pid) do
      pid when is_pid(pid) -> send(pid, message)
      _ -> :ok
    end
  end
end

defmodule PhoenixKit.Integration.Sitemap.RaisingSEO do
  @moduledoc false
  def sitemap_controller, do: PhoenixKit.Integration.Sitemap.FakeSEO.Controller
  def sitemap_doctor_findings(_prefix), do: raise("tables missing")
end

defmodule PhoenixKit.Integration.Sitemap.ExitingSEO do
  @moduledoc false
  def sitemap_controller, do: PhoenixKit.Integration.Sitemap.FakeSEO.Controller
  def sitemap_rebuild, do: exit(:offline)
end

defmodule PhoenixKit.Integration.Sitemap.FakeSEOModule do
  @moduledoc false
  # The package as the registry sees it: a module holding the same key.
  use PhoenixKit.Module

  @impl PhoenixKit.Module
  def module_key, do: "sitemap"
  @impl PhoenixKit.Module
  def module_name, do: "SEO"
  @impl PhoenixKit.Module
  def enabled?, do: true
  @impl PhoenixKit.Module
  def enable_system, do: :ok
  @impl PhoenixKit.Module
  def disable_system, do: :ok
end

defmodule PhoenixKit.Integration.Sitemap.SeoStepAsideTest do
  @moduledoc """
  The sitemap has moved to `phoenix_kit_seo`. Without it, core's frozen copy keeps
  serving the sitemap a site already has; with it, core steps aside: its routes
  dispatch to the module's controller, its registry entry (children, schedule,
  settings tab) is gone, and the worker, the rebuild request and the doctor
  forward to the module.

  The module is faked through `config :phoenix_kit, :sitemap_seo_module`.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias Mix.Tasks.PhoenixKit.Doctor
  alias Mix.Tasks.PhoenixKit.Update
  alias PhoenixKit.Integration.Sitemap.{ExitingSEO, FakeSEO, FakeSEOModule, RaisingSEO}
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.FileStorage
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Integration

  defp install_fake_seo(module \\ FakeSEO) do
    Application.put_env(:phoenix_kit, :sitemap_seo_module, module)
    Application.put_env(:phoenix_kit, :fake_seo_test_pid, self())

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :sitemap_seo_module)
      Application.delete_env(:phoenix_kit, :fake_seo_test_pid)
    end)
  end

  defp compile_router do
    module = Module.concat(__MODULE__, "Router#{System.unique_integer([:positive])}")

    Code.compile_quoted(
      quote do
        defmodule unquote(module) do
          use PhoenixKitWeb, :router

          import PhoenixKitWeb.Integration
          import PhoenixKitWeb.Users.Auth

          pipeline :browser do
            plug :accepts, ["html"]
          end

          phoenix_kit_routes()
        end
      end
    )

    module
  end

  defp plug_for(router, path) do
    case Phoenix.Router.route_info(router, "GET", path, "example.com") do
      %{plug: plug} -> plug
      :error -> nil
    end
  end

  defp modules_page(conn) do
    {user, _token} = create_admin_user()

    {:ok, _view, html} =
      conn
      |> Phoenix.ConnTest.init_test_session(%{})
      |> log_in_user(user)
      |> live(Routes.path("/admin/modules"))

    html
  end

  defp paths(router), do: router.__routes__() |> Enum.map(& &1.path) |> MapSet.new()

  describe "without phoenix_kit_seo (an upgraded site)" do
    test "core is the sitemap: seo_module/0 is nil, core stays registered" do
      assert Sitemap.seo_module() == nil
      refute Sitemap.seo_installed?()
      assert Sitemap in ModuleRegistry.all_modules()
      assert Sitemap in ModuleRegistry.internal_modules()
    end

    test "a site with the sitemap on keeps being served /sitemap.xml by core", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
      {:ok, _} = Settings.update_setting("site_url", "https://upgraded.example.com")
      # An upgrade replaces the dependency, and the generated files with it: the
      # first request regenerates them.
      FileStorage.clear_all()
      on_exit(&FileStorage.clear_all/0)

      conn = get(conn, "/sitemap.xml")

      assert conn.status == 200
      assert conn.resp_body =~ "<sitemapindex" or conn.resp_body =~ "<urlset"
      assert conn.resp_body =~ "https://upgraded.example.com"
    end

    test "the Modules page shows core's Sitemap card", %{conn: conn} do
      assert modules_page(conn) =~ ~s(id="module-card-sitemap")
    end

    test "core's Sitemap card has no switch, points to phoenix_kit_seo and refuses a toggle",
         %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", false)
      {user, _token} = create_admin_user()

      {:ok, view, _html} =
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> log_in_user(user)
        |> live(Routes.path("/admin/modules"))

      refute has_element?(view, ~s(#module-card-sitemap [phx-click="toggle_module"]))
      assert has_element?(view, "#module-card-sitemap", "Disabled")
      assert has_element?(view, "#module-card-sitemap-moved", "phoenix_kit_seo")

      assert render_click(view, "toggle_module", %{"key" => "sitemap"}) =~
               "The sitemap has moved to phoenix_kit_seo"

      refute Settings.get_boolean_setting("sitemap_enabled", false)
    end

    # A site with the sitemap off is sent to its Modules card on opening the
    # page; an open page sees the switch go off through the settings broadcast.
    test "a sitemap switched off while its page is open says why Regenerate All is disabled",
         %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
      {user, _token} = create_admin_user()

      {:ok, view, _html} =
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> log_in_user(user)
        |> live(Routes.path("/admin/settings/sitemap"))

      refute has_element?(view, "#sitemap-regenerate-off")

      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", false)
      send(view.pid, {:sitemap_settings_changed, %{type: :enabled_changed}})

      assert has_element?(view, "#sitemap-regenerate-off", "nothing to regenerate")
    end

    test "a reconnect does not send the read-only page's selects back", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
      {user, _token} = create_admin_user()

      {:ok, view, _html} =
        conn
        |> Phoenix.ConnTest.init_test_session(%{})
        |> log_in_user(user)
        |> live(Routes.path("/admin/settings/sitemap"))

      assert has_element?(view, ~s(#sitemap-style-form[phx-auto-recover="ignore"]))
      assert has_element?(view, ~s(#sitemap-interval-form[phx-auto-recover="ignore"]))
    end

    test "the router dispatches to core's controller and declares the settings page" do
      router = compile_router()

      assert plug_for(router, "/sitemap.xml") == Sitemap.Web.Controller
      assert plug_for(router, "/assets/sitemap/table") == Sitemap.Web.Controller
      refute Enum.any?(paths(router), &String.contains?(&1, "indexnow"))
      assert Enum.any?(paths(router), &String.ends_with?(&1, "/admin/settings/sitemap"))
    end

    test "the doctor and the updater name the package to add while the sitemap is on" do
      assert {[], [notice]} = Doctor.sitemap_module_findings(nil, true, "public")
      assert notice =~ "phoenix_kit_seo"
      assert notice =~ ~s({:phoenix_kit_seo, "~> 0.1"})
      assert notice =~ "keeps serving"

      assert Doctor.sitemap_module_findings(nil, false, "public") == {[], []}

      assert Sitemap.moved_notice(true, false) == notice
      assert Sitemap.moved_notice(false, false) == nil
      assert Sitemap.moved_notice(true, true) == nil

      assert Update.sitemap_moved_message(notice) =~ "Sitemap: " <> notice
    end
  end

  describe "with phoenix_kit_seo installed" do
    setup do
      install_fake_seo()
      :ok
    end

    test "seo_module/0 names it, and core's Sitemap leaves the registry" do
      assert Sitemap.seo_module() == FakeSEO
      assert Sitemap.seo_installed?()

      # What the registry registers when it starts.
      internal = ModuleRegistry.internal_modules()
      refute Sitemap in internal
      assert PhoenixKit.Modules.Crawlers in internal
    end

    test "a package found after boot: a rescan takes core's Sitemap out, and the package holds the key" do
      on_exit(fn ->
        ModuleRegistry.unregister(FakeSEOModule)

        unless Sitemap in ModuleRegistry.all_modules(),
          do: ModuleRegistry.register(Sitemap)
      end)

      assert Sitemap in ModuleRegistry.all_modules()
      {:ok, _} = ModuleRegistry.rescan()
      refute Sitemap in ModuleRegistry.all_modules()

      :ok = ModuleRegistry.register(FakeSEOModule)
      assert ModuleRegistry.get_by_key("sitemap") == FakeSEOModule

      assert Enum.count(ModuleRegistry.all_modules(), &(&1.module_key() == "sitemap")) == 1
    end

    test "a forwarded job gets the module's 50-minute budget, not core's 10" do
      assert SchedulerWorker.timeout(%Oban.Job{}) == :timer.minutes(50)

      Application.delete_env(:phoenix_kit, :sitemap_seo_module)
      assert SchedulerWorker.timeout(%Oban.Job{}) == :timer.minutes(10)
    end

    test "a module rebuild that exits does not fail Crawlers' noindex switch" do
      install_fake_seo(ExitingSEO)

      assert {:ok, _} = Crawlers.update_no_index(true)
      assert Crawlers.no_index_enabled?()
    end

    test "every sitemap route goes to the module's controller, with its IndexNow key file" do
      router = compile_router()
      controller = FakeSEO.sitemap_controller()

      for path <- [
            "/sitemap.xml",
            "/sitemap.html",
            "/sitemaps/sitemap-static.xml",
            "/sitemap.xsl",
            "/assets/sitemap/table",
            "/assets/sitemap-index/table",
            "/indexnow-abc123.txt"
          ] do
        assert plug_for(router, path) == controller, "#{path} does not reach the SEO module"
      end

      assert Integration.sitemap_controller(FakeSEO) == controller
      assert Integration.sitemap_controller(nil) == Sitemap.Web.Controller

      # The module's settings tab declares the page: core does not.
      refute Enum.any?(paths(router), &String.ends_with?(&1, "/admin/settings/sitemap"))

      conn = Phoenix.ConnTest.build_conn(:get, "/sitemap.xml") |> router.call(router.init([]))
      assert conn.resp_body == "seo:xml"
    end

    test "the Modules page draws no card of core's Sitemap (the module gets its own)",
         %{conn: conn} do
      refute modules_page(conn) =~ ~s(id="module-card-sitemap")
    end

    test "core's worker hands its jobs to the module" do
      args = %{"scheduled" => false, "manual" => true, "source" => "publishing"}

      assert :ok = SchedulerWorker.perform(%Oban.Job{args: args})
      assert_receive {:seo_perform, ^args}
    end

    test "a rebuild request (Crawlers' noindex switch) goes to the module" do
      assert :ok = Generator.invalidate_and_regenerate()
      assert_receive :seo_rebuild

      {:ok, _} = Crawlers.update_no_index(true)
      assert_receive :seo_rebuild
    end

    test "the doctor adds the module's findings and does not ask for the package" do
      assert Doctor.sitemap_module_findings(FakeSEO, true, "public") ==
               {["Published 3 URLs (public)."], ["The last build failed."]}
    end

    test "a module whose findings raise is a warning, not a crashed doctor" do
      install_fake_seo(RaisingSEO)

      assert {[], [warning]} = Doctor.sitemap_module_findings(RaisingSEO, true, "public")
      assert warning =~ "tables missing"
    end
  end
end
