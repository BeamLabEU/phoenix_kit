defmodule PhoenixKit.Integration.Sitemap.DomainGenerationProviderStub do
  @moduledoc false
  def domains do
    [
      %{host: "gen.example.com", language: "en", primary: true},
      %{host: "gen.example.fr", language: "fr", primary: false}
    ]
  end
end

defmodule PhoenixKit.Integration.Sitemap.DomainGenerationDisabledSourceStub do
  @moduledoc """
  A sitemap source that is always disabled, used to prove that domain-mode
  generation in INDEX mode honors `enabled?/0` the same way the legacy
  per-module files do (unlike flat mode's documented force-collect).
  """
  @behaviour PhoenixKit.Modules.Sitemap.Sources.Source

  alias PhoenixKit.Modules.Sitemap.UrlEntry

  @impl true
  def source_name, do: :disabled_stub

  @impl true
  def enabled?, do: false

  @impl true
  def collect(_opts) do
    [
      UrlEntry.new(%{
        loc: "https://gen.example.com/secret-disabled-page",
        source: :disabled_stub
      })
    ]
  end
end

defmodule PhoenixKit.Integration.Sitemap.DomainGenerationTest do
  @moduledoc """
  End-to-end plumbing of DomainMode through Generator and Store: per-host
  files published in the same generation as the legacy set, noindex
  publishes empty per-host urlsets, and a host that left the provider is no
  longer published.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Integration.Sitemap.DomainGenerationDisabledSourceStub, as: DisabledSource
  alias PhoenixKit.Integration.Sitemap.DomainGenerationProviderStub, as: Stub
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.FileStorage
  alias PhoenixKit.Modules.Sitemap.Generator
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.Settings

  @base_url "https://gen.example.com"

  setup do
    {:ok, _} = Settings.update_boolean_setting("sitemap_enabled", true)
    {:ok, _} = Settings.update_setting("site_url", @base_url)
    {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", false)

    Application.put_env(:phoenix_kit, :sitemap_domains_provider, {Stub, :domains})

    on_exit(fn -> Application.delete_env(:phoenix_kit, :sitemap_domains_provider) end)

    :ok
  end

  test "generation publishes per-host files in the same generation as the legacy set" do
    assert {:ok, %{generation: generation}} = Generator.generate_all(base_url: @base_url)

    assert Enum.sort(FileStorage.list_domain_hosts()) == ["gen.example.com", "gen.example.fr"]
    assert {:ok, com} = FileStorage.load_domain_file("gen.example.com")
    assert {:ok, _fr} = FileStorage.load_domain_file("gen.example.fr")
    assert com =~ "<urlset"
    assert FileStorage.index_exists?()

    pointers = Store.published_pointers()
    assert Enum.all?(pointers, &(&1.generation == generation))
    assert Enum.sort(Enum.map(pointers, & &1.host)) == ["", "gen.example.com", "gen.example.fr"]
  end

  test "noindex publishes empty urlsets per host" do
    {:ok, _} = Settings.update_boolean_setting("crawlers_no_index", true)
    assert {:ok, %{total_urls: 0}} = Generator.generate_all(base_url: @base_url)

    {:ok, xml} = FileStorage.load_domain_file("gen.example.com")
    assert xml =~ "<urlset"
    refute xml =~ "<loc>"
  end

  test "a host the provider no longer lists is no longer published" do
    {:ok, _} = Generator.generate_all(base_url: @base_url)
    assert "gen.example.fr" in FileStorage.list_domain_hosts()

    Application.delete_env(:phoenix_kit, :sitemap_domains_provider)
    {:ok, _} = Generator.generate_all(base_url: @base_url)
    assert FileStorage.list_domain_hosts() == []
    assert Enum.map(Store.published_pointers(), & &1.host) == [""]
  end

  test "index mode domain files exclude disabled sources (no force-collect leak)" do
    # flat_mode?/0 is driven by router_discovery_enabled?/0 — disable it so
    # generation takes the INDEX path, where the per-module files have
    # always honored `enabled?/0`. Domain-mode generation must match that
    # guarantee instead of force-collecting a disabled source's URLs.
    {:ok, _} = Settings.update_boolean_setting("sitemap_router_discovery_enabled", false)
    refute Sitemap.flat_mode?()

    original_sitemap_env = Application.get_env(:phoenix_kit, :sitemap, [])
    Application.put_env(:phoenix_kit, :sitemap, sources: [DisabledSource])

    on_exit(fn ->
      Application.put_env(:phoenix_kit, :sitemap, original_sitemap_env)
    end)

    assert {:ok, _} = Generator.generate_all(base_url: @base_url, allow_empty: true)

    {:ok, xml} = FileStorage.load_domain_file("gen.example.com")
    refute xml =~ "secret-disabled-page"
  end
end
