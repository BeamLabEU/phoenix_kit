defmodule PhoenixKit.Dashboard.AdminSettingsEntryTest do
  @moduledoc """
  The Settings entry of the admin menu and the page behind it.

  The entry is visible (`AdminTabs.settings_visible?/1`) to any scope holding
  the core `"settings"` permission, `"media.manage"`, `"integrations_system"`,
  `"api"`, or any feature module's settings-subtab permission. Issue #842 was a
  role holding only a module's settings permission that saw the entry, clicked
  it and was refused: the entry led to General, gated by `"settings"` alone.

  The entry now opens the Settings overview (`/admin/settings`), which lists
  the sections a viewer can open and is gated by the very function that shows
  the entry, so the two cannot disagree. General is a subtab like the others.

  These tests cover the static shape and the gate; the rendered link is
  covered in `PhoenixKitWeb.Components.Dashboard.AdminSidebarSettingsEntryTest`
  and the page in `PhoenixKitWeb.Live.Settings.OverviewTest`.
  """

  use ExUnit.Case, async: true

  alias PhoenixKit.Dashboard.AdminTabs
  alias PhoenixKit.Users.Auth.{Scope, User}
  alias PhoenixKitWeb.Live.Settings.Overview
  alias PhoenixKitWeb.Users.Auth

  defp scope(permissions) do
    %Scope{
      user: %User{uuid: "0193a5e4-0000-7000-8000-0000000000ab", email: "entry@example.com"},
      authenticated?: true,
      cached_roles: ["Editor"],
      cached_permissions: MapSet.new(permissions)
    }
  end

  test "the Settings entry opens its own page, not its first subtab" do
    parent = Enum.find(AdminTabs.settings_tabs(), &(&1.id == :admin_settings))

    assert %{path: "/admin/settings", match: :exact, redirect_to_first_subtab: false} = parent
  end

  test "General is the first core subtab and has a path of its own" do
    tabs = AdminTabs.settings_tabs()
    general = Enum.find(tabs, &(&1.id == :admin_settings_general))

    subtab_priorities =
      tabs
      |> Enum.filter(&(&1.parent == :admin_settings))
      |> Enum.map(& &1.priority)

    assert general.priority == Enum.min(subtab_priorities)
    assert general.path == "/admin/settings/general"
    assert general.permission == "settings"
  end

  describe "the overview's gate is the entry's visibility" do
    test "a role holding only a module's settings permission may open it" do
      assert AdminTabs.settings_visible?(scope(["sitemap"]))
      assert Auth.can_access_admin_view?(scope(["sitemap"]), Overview, :index)
    end

    test "so may a holder of the core settings permission" do
      assert Auth.can_access_admin_view?(scope(["settings"]), Overview, :index)
    end

    test "a role with nothing under Settings may not" do
      refute AdminTabs.settings_visible?(scope(["users"]))
      refute Auth.can_access_admin_view?(scope(["users"]), Overview, :index)
    end

    test "nor may a visitor outside the admin area" do
      refute Auth.can_access_admin_view?(nil, Overview, :index)
      refute Auth.can_access_admin_view?(scope([]), Overview, :index)
    end

    test "the overview has no permission key of its own" do
      assert Auth.permission_key_for_admin_view(Overview, :index) == nil
    end
  end
end
