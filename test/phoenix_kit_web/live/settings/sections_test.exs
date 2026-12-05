defmodule PhoenixKitWeb.Live.Settings.SectionsTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.Dashboard.{AdminTabs, Tab}
  alias PhoenixKit.Modules.{Crawlers, Sitemap}
  alias PhoenixKitWeb.Live.Settings.Sections

  defp core_sections, do: Sections.from_tabs(AdminTabs.settings_tabs())

  defp tab(attrs) do
    struct!(
      %Tab{
        id: :admin_settings_bookings,
        label: "Bookings",
        parent: :admin_settings,
        level: :admin
      },
      attrs
    )
    |> Map.update!(:path, &Tab.resolve_path_string(&1 || "bookings", :settings))
  end

  defp labels(results), do: Enum.map(results, & &1.label)

  describe "from_tabs/1" do
    test "lists the subtabs of Settings in menu order, General first" do
      assert [%{id: :admin_settings_general, path: "/admin/settings/general"} | rest] =
               core_sections()

      assert :admin_settings_users in Enum.map(rest, & &1.id)
      refute Enum.any?(core_sections(), &(&1.id == :admin_settings))
    end

    test "a section carries its translated label, description and groups" do
      general = Enum.find(core_sections(), &(&1.id == :admin_settings_general))

      assert %{label: "General", icon: "hero-cog-6-tooth", description: description} = general
      assert is_binary(description)

      assert %{path: "/admin/settings/general?tab=datetime", items: items} =
               Enum.find(general.groups, &(&1.label == "Date & Time"))

      assert "Time Zone" in Enum.map(items, & &1.label)
    end

    test "a group opens its own page, its tab, or the section" do
      section =
        [
          tab(
            metadata: %{
              search: [
                %{label: "Reminders", path: "bookings/reminders"},
                %{label: "Hours", tab: "opening hours"},
                %{label: "Everything"}
              ]
            }
          )
        ]
        |> Sections.from_tabs()
        |> hd()

      assert [
               %{label: "Reminders", path: "/admin/settings/bookings/reminders"},
               %{label: "Hours", path: "/admin/settings/bookings?tab=opening+hours"},
               %{label: "Everything", path: "/admin/settings/bookings"}
             ] = section.groups
    end

    test "metadata written by a module is read without raising" do
      malformed = [
        tab(metadata: %{description: 42, keywords: :nope, search: "not a list"}),
        tab(
          id: :admin_settings_other,
          metadata: %{search: [nil, %{}, %{label: 7}, %{label: "Kept", items: [nil, %{}, "One"]}]}
        )
      ]

      assert [
               %{description: nil, keywords: "", groups: []},
               %{groups: [%{label: "Kept", items: [%{label: "One"}]}]}
             ] = Sections.from_tabs(malformed)
    end

    test "leaves out what is not a page of this site under Settings" do
      tabs = [
        tab(id: :elsewhere, parent: :admin_modules),
        tab(id: :outside, external: true),
        tab(id: :line, metadata: %{type: :divider}),
        tab(id: :kept)
      ]

      assert [%{id: :kept}] = Sections.from_tabs(tabs)
    end

    test "a module's section is marked, and described by the module when its tab says nothing" do
      tabs = [
        tab(id: :admin_settings_bookings, permission: "bookings"),
        tab(
          id: :admin_settings_rooms,
          permission: "rooms",
          metadata: %{description: "Said by the tab"}
        ),
        tab(id: :admin_settings_host, permission: "host_key")
      ]

      opts = [
        module_tab_ids: [:admin_settings_bookings, :admin_settings_rooms],
        module_descriptions: %{"bookings" => "Said by the module", "rooms" => "Not used"}
      ]

      assert [
               %{id: :admin_settings_bookings, module?: true, description: "Said by the module"},
               %{id: :admin_settings_rooms, module?: true, description: "Said by the tab"},
               %{id: :admin_settings_host, module?: false, description: nil}
             ] = Sections.from_tabs(tabs, opts)
    end

    test "a module's sentence is searched like any description" do
      sections =
        Sections.from_tabs([tab(permission: "bookings")],
          module_tab_ids: [:admin_settings_bookings],
          module_descriptions: %{"bookings" => "Appointments and opening hours"}
        )

      assert [%{kind: :section, label: "Bookings"}] = Sections.search(sections, "appointments")
    end

    test "the two modules that live in core are sections of their own, with a description" do
      tabs =
        Enum.map(
          Crawlers.settings_tabs() ++ Sitemap.settings_tabs(),
          &Tab.resolve_path(&1, :settings)
        )

      assert [
               %{id: :admin_settings_crawlers, description: crawlers, groups: [_ | _]},
               %{id: :admin_settings_sitemap, description: sitemap, groups: [_ | _]}
             ] = Sections.from_tabs(tabs)

      assert is_binary(crawlers) and is_binary(sitemap)
    end

    test "a tab without a gettext backend is shown as written" do
      assert [%{label: "Bookings", description: "Slots and reminders"}] =
               Sections.from_tabs([tab(metadata: %{description: "Slots and reminders"})])
    end
  end

  describe "search/2" do
    test "finds a setting and says where it is" do
      assert [
               %{
                 kind: :item,
                 label: "Time Zone",
                 context: ["General", "Date & Time"],
                 path: "/admin/settings/general?tab=datetime"
               }
               | _
             ] = Sections.search(core_sections(), "time zone")
    end

    test "ignores case, accents and punctuation" do
      assert [%{label: "Time Zone"} | _] = Sections.search(core_sections(), "  TIME-zöne ")
      assert [%{label: "Sign-in (OAuth)"} | _] = Sections.search(core_sections(), "sign in oauth")
    end

    test "finds a section and a group by a keyword nobody sees" do
      assert "Emails Transactional" in labels(Sections.search(core_sections(), "smtp"))
      assert "Date & Time" in labels(Sections.search(core_sections(), "timezone"))
    end

    test "every word has to be found" do
      assert Sections.search(core_sections(), "time zone xyzzy") == []
    end

    test "a section's name does not list everything on its page" do
      results = Sections.search(core_sections(), "organization")

      assert [%{kind: :section, label: "Organization"} | _] = results
      refute "IBAN" in labels(results)
    end

    test "a word of the section narrows a setting found in several places" do
      assert [%{label: "Sessions", context: ["Users"]} | _] =
               Sections.search(core_sections(), "users sessions")
    end

    test "a section result carries its description, a setting its trail" do
      assert [%{kind: :section, context: [], description: description} | _] =
               Sections.search(core_sections(), "integrations")

      assert is_binary(description)
    end

    test "a blank query, or none, finds nothing" do
      assert Sections.search(core_sections(), "") == []
      assert Sections.search(core_sections(), "   ") == []
      assert Sections.search(core_sections(), nil) == []
    end

    test "is searched in the language shown and by the English name" do
      Gettext.with_locale(PhoenixKitWeb.Gettext, "de", fn ->
        shown = Gettext.dgettext(PhoenixKitWeb.Gettext, "default", "Time Zone")
        assert shown != "Time Zone"

        assert [%{label: ^shown} | _] = Sections.search(core_sections(), shown)
        assert [%{label: ^shown} | _] = Sections.search(core_sections(), "time zone")
      end)
    end

    test "the same destination under the same name is listed once" do
      section =
        tab(metadata: %{search: [%{label: "Hours", tab: "a", items: ["Hours", "Hours"]}]})

      assert [%{label: "Hours", path: "/admin/settings/bookings?tab=a"}] =
               [section] |> Sections.from_tabs() |> Sections.search("hours")
    end
  end

  describe "switcher/2" do
    test "lists the sections and ticks the open one" do
      assert %{title: "Settings", items: items} =
               Sections.switcher(core_sections(), "/admin/settings/users")

      assert [%{label: "Users", current: true}] = Enum.filter(items, & &1.current)

      assert Enum.find(items, &(&1.label == "General")).navigate =~ "/admin/settings/general"
    end

    test "a page under a section is that section's" do
      assert %{items: items} =
               Sections.switcher(core_sections(), "/admin/settings/media/buckets/new?x=1")

      assert [%{label: "Media"}] = Enum.filter(items, & &1.current)
    end

    test "nothing on the overview, outside Settings, or with nowhere else to go" do
      assert Sections.switcher(core_sections(), "/admin/settings") == nil
      assert Sections.switcher(core_sections(), "/admin/users") == nil
      assert Sections.switcher(core_sections(), nil) == nil

      one = Sections.from_tabs([tab([])])
      assert Sections.switcher(one, "/admin/settings/bookings") == nil
    end
  end

  describe "with_switcher/1" do
    test "a page outside Settings keeps its trail" do
      crumbs = [%{label: "Contacts", path: "/admin/crm/contacts"}]

      assert {^crumbs, nil} =
               Sections.with_switcher(%{
                 page_section_path: "/admin/crm",
                 page_crumbs: crumbs,
                 current_path: "/admin/crm/contacts/1"
               })

      assert {[], nil} = Sections.with_switcher(%{})
    end

    test "a switcher the page put there itself is kept" do
      own = %{title: "Mine", items: []}

      assert {[], ^own} =
               Sections.with_switcher(%{
                 page_section_path: "/admin/settings",
                 page_title_switcher: own,
                 current_path: "/admin/settings/users"
               })

      crumbs = [%{label: "Media", switcher: own}]

      assert {^crumbs, nil} =
               Sections.with_switcher(%{
                 page_section_path: "/admin/settings",
                 page_crumbs: crumbs,
                 current_path: "/admin/settings/media/buckets/new"
               })
    end
  end
end
