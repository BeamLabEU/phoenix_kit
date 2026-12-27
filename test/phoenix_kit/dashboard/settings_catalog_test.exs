defmodule PhoenixKit.Dashboard.SettingsCatalogTest do
  @moduledoc """
  The catalogue names what the core settings pages show, by msgid. Nothing
  extracts those strings from the catalogue, so a label reworded on its page
  would leave the overview showing the old one, untranslated. This reads the
  pages and fails on a catalogue string that is no longer there, and on a tab
  id the page does not have.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Dashboard.{AdminTabs, SettingsCatalog, Tab}
  alias PhoenixKit.Modules.{Crawlers, Sitemap}

  # Where each catalogued tab's strings are written.
  @sources %{
    admin_settings_general: ~w(
      lib/phoenix_kit_web/live/settings.ex
      lib/phoenix_kit_web/live/settings.html.heex
      lib/phoenix_kit_web/live/settings/cleanup.ex
    ),
    admin_settings_authorization: ~w(
      lib/phoenix_kit_web/live/settings/authorization.ex
      lib/phoenix_kit_web/live/settings/authorization.html.heex
    ),
    admin_settings_organization: ~w(
      lib/phoenix_kit_web/live/settings/organization.ex
      lib/phoenix_kit_web/live/settings/organization.html.heex
    ),
    admin_settings_users: ~w(
      lib/phoenix_kit_web/live/settings/users.ex
      lib/phoenix_kit_web/live/settings/users.html.heex
    ),
    admin_settings_website_access: ~w(
      lib/phoenix_kit_web/live/settings/website_access.ex
      lib/phoenix_kit_web/live/settings/website_access.html.heex
    ),
    admin_settings_email_sending: ~w(
      lib/phoenix_kit_web/live/settings/email_sending.ex
      lib/phoenix_kit_web/live/settings/email_sending.html.heex
      lib/phoenix_kit_web/live/settings/email_preview.ex
    ),
    admin_settings_notification_messages: ~w(
      lib/phoenix_kit_web/live/settings/notification_messages.ex
    ),
    admin_settings_emails_bulk: ~w(
      lib/phoenix_kit_web/live/settings/send_profiles.ex
      lib/phoenix_kit_web/live/settings/send_profiles.html.heex
    ),
    admin_settings_integrations: ~w(
      lib/phoenix_kit_web/live/settings/integrations.ex
      lib/phoenix_kit_web/live/settings/integrations.html.heex
    ),
    admin_settings_api: ~w(
      lib/phoenix_kit_web/live/settings/api.ex
      lib/phoenix_kit_web/live/settings/api.html.heex
    ),
    admin_settings_console: ~w(
      lib/phoenix_kit_web/live/settings/console.ex
    ),
    admin_settings_languages: ~w(
      lib/phoenix_kit_web/live/modules/languages.ex
      lib/phoenix_kit_web/live/modules/languages.html.heex
    ),
    admin_settings_media: ~w(
      lib/modules/storage/web/settings.ex
      lib/modules/storage/web/settings.html.heex
    ),
    admin_settings_crawlers: ~w(
      lib/phoenix_kit_web/live/settings/crawlers.ex
      lib/phoenix_kit_web/live/settings/crawlers.html.heex
    ),
    admin_settings_sitemap: ~w(
      lib/modules/sitemap/web/settings.ex
      lib/modules/sitemap/web/settings.html.heex
    )
  }

  # Tabs a page builds from data, not from a literal list in its source.
  @data_driven_tabs %{admin_settings_website_access: ~w(gate redirect maintenance no_index)}

  # The two modules that still live in core are asked directly: the registry
  # `AdminTabs.settings_tabs/0` reads them from may be empty in a unit run.
  defp settings_tabs do
    in_core_modules =
      Enum.map(
        Crawlers.settings_tabs() ++ Sitemap.settings_tabs(),
        &Tab.resolve_path(&1, :settings)
      )

    (AdminTabs.settings_tabs() ++ in_core_modules)
    |> Enum.filter(&(&1.parent == :admin_settings))
    |> Map.new(&{&1.id, &1})
  end

  defp source(tab_id) do
    @sources
    |> Map.fetch!(tab_id)
    |> Enum.map_join("\n", &File.read!/1)
  end

  # Every string literal handed to a gettext call in `source`, unescaped.
  defp msgids(source) do
    ~r/gettext\(\s*"((?:[^"\\]|\\.)*)"/s
    |> Regex.scan(source, capture: :all_but_first)
    |> MapSet.new(fn [literal] -> Macro.unescape_string(literal) end)
  end

  defp catalogued(%Tab{metadata: metadata}) do
    groups = Map.get(metadata, :search, [])

    items =
      for group <- groups, item <- Map.get(group, :items, []) do
        if is_binary(item), do: item, else: item.label
      end

    List.wrap(metadata[:description]) ++ Enum.map(groups, & &1.label) ++ items
  end

  test "every core settings tab has a catalogue entry and a source list" do
    tabs = settings_tabs()

    for id <- SettingsCatalog.tab_ids() do
      assert Map.has_key?(tabs, id), "#{inspect(id)} is catalogued but is no settings tab"
    end

    assert Map.has_key?(tabs, :admin_settings_crawlers)
    assert Map.has_key?(tabs, :admin_settings_sitemap)

    for {id, tab} <- tabs do
      assert is_binary(tab.metadata[:description]),
             "settings tab #{inspect(id)} has no description for the overview"

      assert Map.has_key?(@sources, id),
             "settings tab #{inspect(id)} is missing from @sources of this test"
    end
  end

  test "every catalogued string is shown by its page" do
    for {id, tab} <- settings_tabs() do
      on_page = id |> source() |> msgids()

      for msgid <- catalogued(tab) do
        assert msgid in on_page,
               "#{inspect(id)} catalogues #{inspect(msgid)}, which its page no longer shows"
      end
    end
  end

  test "every catalogued tab id is a tab of its page" do
    for {id, tab} <- settings_tabs(), %{tab: tab_id} <- Map.get(tab.metadata, :search, []) do
      known? =
        tab_id in Map.get(@data_driven_tabs, id, []) or
          source(id) =~ ~s(id: "#{tab_id}")

      assert known?, "#{inspect(id)} catalogues the tab #{inspect(tab_id)}, which its page lacks"
    end
  end

  test "a group's own page is a path under Settings" do
    for {_id, tab} <- settings_tabs(), %{path: path} <- Map.get(tab.metadata, :search, []) do
      refute String.starts_with?(path, "/")
      assert Tab.resolve_path_string(path, :settings) =~ ~r{\A/admin/settings/[a-z/-]+\z}
    end
  end

  test "a tab's own metadata wins over the catalogue" do
    tab = %Tab{id: :admin_settings_general, metadata: %{description: "Mine"}}
    assert %{description: "Mine", search: [_ | _]} = SettingsCatalog.put_metadata(tab).metadata
  end
end
