defmodule PhoenixKit.Integration.Sitemap.RouterDiscoveryKitRoutesTest do
  @moduledoc """
  The kit's own routes stay out of the sitemap wherever the kit is mounted.

  The path patterns know `/admin` and `/phoenix_kit`. Under another
  `url_prefix` or `admin_path` neither matches, so the admin area is kept out
  by its on_mount hook and the technical endpoints by their pipeline or their
  `sitemap: false` metadata.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Modules.Sitemap.Sources.RouterDiscovery
  alias PhoenixKit.Settings

  @base_url "https://example.test"

  defmodule DummyController do
    @moduledoc false
    use Phoenix.Controller, formats: []

    def page(conn, _), do: conn
  end

  defmodule DummyLive do
    @moduledoc false
    use Phoenix.LiveView

    def render(assigns), do: ~H""
  end

  defmodule TestRouter do
    @moduledoc false
    use Phoenix.Router

    import Phoenix.LiveView.Router

    pipeline :browser do
      plug :accepts, ["html"]
    end

    pipeline :phoenix_kit_api_v1 do
      plug :accepts, ["json"]
    end

    scope "/" do
      pipe_through :browser
      get "/about", DummyController, :page
      get "/pk/access", DummyController, :page, metadata: %{sitemap: false}
    end

    scope "/pk" do
      pipe_through [:phoenix_kit_api_v1]
      get "/push/sw.js", DummyController, :page
    end

    scope "/pk" do
      pipe_through :browser

      live_session :general_review_admin,
        on_mount: [{PhoenixKitWeb.Users.Auth, :phoenix_kit_ensure_admin}] do
        live "/backoffice/users/live_sessions", DummyLive, :index
      end

      live_session :general_review_public do
        live "/pricing", DummyLive, :index
      end
    end
  end

  setup do
    previous = Application.get_env(:phoenix_kit, :router)
    Application.put_env(:phoenix_kit, :router, TestRouter)
    {:ok, _} = Settings.update_boolean_setting("sitemap_router_discovery_enabled", true)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit, :router, previous),
        else: Application.delete_env(:phoenix_kit, :router)
    end)

    :ok
  end

  test "admin pages and technical endpoints are left out under a custom prefix" do
    locs = RouterDiscovery.collect(base_url: @base_url) |> Enum.map(& &1.loc) |> Enum.sort()

    assert locs == ["#{@base_url}/about", "#{@base_url}/pk/pricing"]
  end

  test "the kit's technical GET routes are tagged out of the sitemap" do
    routes = Phoenix.Router.routes(PhoenixKitWeb.Router)

    for suffix <- ~w(/access /access/status /push/install /push/sw.js
                     /push/manifest.webmanifest /oauth/authorize) do
      matching = Enum.filter(routes, &(&1.verb == :get and String.ends_with?(&1.path, suffix)))

      assert matching != [], "no GET route ends with #{suffix}"

      for route <- matching do
        assert route.metadata[:sitemap] == false, "#{route.path} is not tagged sitemap: false"
      end
    end
  end

  test "the versioned API pipeline is one of the JSON pipelines" do
    assert :phoenix_kit_api_v1 in RouterDiscovery.default_non_page_pipelines()
  end
end
