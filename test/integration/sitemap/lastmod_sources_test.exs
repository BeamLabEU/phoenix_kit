defmodule PhoenixKit.Integration.Sitemap.LastmodSourcesTest do
  @moduledoc """
  Pages without a content date carry no `lastmod` (it is optional in the
  protocol). Static pages used to say "today" and router-discovered pages the
  build time of their module, so every daily build or deploy claimed that
  they had changed, and IndexNow (which sends URLs whose `lastmod` moved)
  resubmitted them all.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Modules.Sitemap.Sources.{RouterDiscovery, Static}
  alias PhoenixKit.Modules.Sitemap.UrlEntry
  alias PhoenixKit.Settings

  @base_url "https://example.test"

  defmodule PageController do
    @moduledoc false
    use Phoenix.Controller, formats: []

    def page(conn, _), do: conn
  end

  defmodule TestRouter do
    @moduledoc false
    use Phoenix.Router

    pipeline :browser do
      plug :accepts, ["html"]
    end

    scope "/" do
      pipe_through :browser
      get "/about", PageController, :page
    end
  end

  test "a custom static URL has no lastmod, and its XML no <lastmod>" do
    {:ok, _} =
      Settings.update_setting(
        "sitemap_custom_urls",
        JSON.encode!([%{"path" => "/lookbook", "title" => "Lookbook"}])
      )

    entry =
      [base_url: @base_url, language: "en", is_default_language: true]
      |> Static.collect()
      |> Enum.find(&(&1.loc == "#{@base_url}/lookbook"))

    assert %UrlEntry{lastmod: nil} = entry
    refute UrlEntry.to_xml(entry) =~ "<lastmod>"
  end

  test "a router-discovered page has no lastmod" do
    previous = Application.get_env(:phoenix_kit, :router)
    Application.put_env(:phoenix_kit, :router, TestRouter)
    {:ok, _} = Settings.update_boolean_setting("sitemap_router_discovery_enabled", true)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit, :router, previous),
        else: Application.delete_env(:phoenix_kit, :router)
    end)

    assert [%UrlEntry{loc: "https://example.test/about", lastmod: nil}] =
             RouterDiscovery.collect(base_url: @base_url)
  end
end
