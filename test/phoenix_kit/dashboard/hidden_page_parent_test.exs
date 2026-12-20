defmodule PhoenixKit.Dashboard.HiddenPageParentTest do
  @moduledoc """
  A hidden admin page (an edit or detail page: `visible: false`, or a
  route-pattern path) lights the tab it names as `parent:` while it is open.
  The module guide has always promised this; the sidebar only ever compared
  visible tabs' paths, so a page outside its parent's path lit nothing.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Dashboard.{Tab, TabHelpers}

  defp tab(attrs), do: struct(Tab, Map.merge(%{match: :prefix, level: :admin}, attrs))

  describe "Tab.matches_route?/2" do
    test "a route pattern matches any value in its place" do
      edit = tab(%{path: "/admin/directory/companies/:uuid/edit"})

      assert Tab.matches_route?(edit, "/admin/directory/companies/0190abc/edit")
      refute Tab.matches_route?(edit, "/admin/directory/companies/new")
      refute Tab.matches_route?(edit, "/admin/directory/companies")
    end

    test "prefix tabs also match deeper pages, exact ones do not" do
      assert Tab.matches_route?(tab(%{path: "/admin/x/:id"}), "/admin/x/1/history")
      refute Tab.matches_route?(tab(%{path: "/admin/x/:id", match: :exact}), "/admin/x/1/history")
    end

    test "a query string is not part of the path" do
      assert Tab.matches_route?(tab(%{path: "/admin/x/:id"}), "/admin/x/1?tab=a")
    end

    test "a plain path matches as matches_path?/2 does" do
      assert Tab.matches_route?(tab(%{path: "/admin/x"}), "/admin/x/new")
      refute Tab.matches_route?(tab(%{path: "/admin/x"}), "/admin/xy")
    end
  end

  describe "TabHelpers.activate_hidden_parents/3" do
    setup do
      agencies = tab(%{id: :agencies, path: "/admin/directory/agencies"})
      artists = tab(%{id: :artists, path: "/admin/directory/artists"})

      hidden = [
        tab(%{
          id: :company_edit,
          path: "/admin/directory/companies/:uuid",
          visible: false,
          parent: :agencies
        }),
        tab(%{id: :secret_edit, path: "/admin/secret/:uuid", visible: false, parent: :secret})
      ]

      %{tabs: [agencies, artists], hidden: hidden}
    end

    test "the open hidden page's parent is marked active", %{tabs: tabs, hidden: hidden} do
      path = "/admin/directory/companies/0190abc"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :agencies)).active
      refute Enum.find(result, &(&1.id == :artists)).active
    end

    test "a parent the viewer cannot see is not added", %{tabs: tabs, hidden: hidden} do
      path = "/admin/secret/1"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.map(result, & &1.id) == [:agencies, :artists]
      refute Enum.any?(result, & &1.active)
    end

    test "the more specific page wins, as in the router", %{tabs: tabs} do
      hidden = [
        tab(%{id: :x_detail, path: "/admin/x/:id", visible: false, parent: :agencies}),
        tab(%{id: :x_new, path: "/admin/x/new", visible: false, parent: :artists})
      ]

      path = "/admin/x/new"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      refute Enum.find(result, &(&1.id == :agencies)).active
      assert Enum.find(result, &(&1.id == :artists)).active

      path = "/admin/x/42"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :agencies)).active
      refute Enum.find(result, &(&1.id == :artists)).active
    end

    test "a visible tab lit by a prefix does not hide the page below it" do
      import_tab = tab(%{id: :import, path: "/admin/m/items/import"})
      items = tab(%{id: :m_items, path: "/admin/m/items-list"})

      hidden = [
        tab(%{id: :item_tab, path: "/admin/m/items/:tab/:uuid", visible: false, parent: :m_items})
      ]

      path = "/admin/m/items/import/42"

      result =
        [import_tab, items]
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :m_items)).active
    end

    test "a hidden page that matched only a prefix does not light a second parent" do
      orders = tab(%{id: :orders, path: "/admin/shop/orders"})
      categories = tab(%{id: :categories, path: "/admin/shop/categories"})

      hidden = [
        tab(%{id: :category, path: "/admin/shop/:slug", visible: false, parent: :categories})
      ]

      path = "/admin/shop/orders/123"

      result =
        [orders, categories]
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :orders)).active
      refute Enum.find(result, &(&1.id == :categories)).active

      # The same hidden page, open on its own, still lights its parent.
      path = "/admin/shop/shoes"

      result =
        [orders, categories]
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :categories)).active
      refute Enum.find(result, &(&1.id == :orders)).active
    end

    test "a trailing glob ranks below a page that ends where the path ends" do
      tabs = [
        tab(%{id: :agencies, path: "/admin/directory/agencies"}),
        tab(%{id: :artists, path: "/admin/directory/artists"})
      ]

      hidden = [
        tab(%{id: :slug, path: "/admin/wiki/:slug", visible: false, parent: :agencies}),
        tab(%{id: :rest, path: "/admin/wiki/:slug/*rest", visible: false, parent: :artists})
      ]

      path = "/admin/wiki/intro"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :agencies)).active
      refute Enum.find(result, &(&1.id == :artists)).active
    end

    test "on equal length, a literal earlier in the path decides" do
      hidden = [
        tab(%{id: :edit, path: "/admin/m/items/:uuid/edit", visible: false, parent: :agencies}),
        tab(%{id: :step, path: "/admin/m/items/import/:step", visible: false, parent: :artists})
      ]

      tabs = [
        tab(%{id: :agencies, path: "/admin/directory/agencies"}),
        tab(%{id: :artists, path: "/admin/directory/artists"})
      ]

      path = "/admin/m/items/import/edit"

      result =
        tabs
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      refute Enum.find(result, &(&1.id == :agencies)).active
      assert Enum.find(result, &(&1.id == :artists)).active
    end

    test "a visible tab that matches more specifically is left to light itself" do
      own = tab(%{id: :x_new_visible, path: "/admin/x/new"})
      other = tab(%{id: :records, path: "/admin/records"})
      hidden = [tab(%{id: :x_detail, path: "/admin/x/:id", visible: false, parent: :records})]
      path = "/admin/x/new"

      result =
        [own, other]
        |> TabHelpers.add_active_state(path)
        |> TabHelpers.activate_hidden_parents(hidden, path)

      assert Enum.find(result, &(&1.id == :x_new_visible)).active
      refute Enum.find(result, &(&1.id == :records)).active
    end

    test "nothing changes on a page that is no hidden page", %{tabs: tabs, hidden: hidden} do
      path = "/admin/directory/artists"
      active = TabHelpers.add_active_state(tabs, path)
      assert TabHelpers.activate_hidden_parents(active, hidden, path) == active
    end
  end
end
