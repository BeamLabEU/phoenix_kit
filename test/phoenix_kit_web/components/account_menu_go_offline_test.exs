defmodule PhoenixKitWeb.Components.AccountMenuGoOfflineTest do
  @moduledoc """
  "Go offline" in the account menus: rendered (hidden) while the site's
  offline mode is on; the browser (`phoenix_kit.js`) shows it only on a page
  that can work offline, greyed out until that page is ready.
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKitWeb.Components.AccountMenu

  setup do
    saved = Application.get_env(:phoenix_kit, :offline)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:phoenix_kit, :offline, saved),
        else: Application.delete_env(:phoenix_kit, :offline)
    end)

    :ok
  end

  test "rendered hidden and disabled, with the words the browser switches between" do
    Application.put_env(:phoenix_kit, :offline, enabled: true)
    html = render_component(&AccountMenu.go_offline_item/1, id: "m-go", scope: nil)
    doc = LazyHTML.from_fragment(html)

    assert [_] =
             doc
             |> LazyHTML.query("li#m-go[data-pk-go-offline].hidden.menu-disabled")
             |> Enum.to_list()

    # The browser shows and enables the row; a patch of the page must not put
    # the server's "hidden" back while the menu is open.
    assert [_] = doc |> LazyHTML.query("li#m-go[phx-update=ignore]") |> Enum.to_list()

    [btn] = doc |> LazyHTML.query("li#m-go button") |> Enum.to_list()
    assert LazyHTML.attribute(btn, "disabled") != []
    assert LazyHTML.attribute(btn, "data-t-unavailable") == ["Not available on this page yet"]

    assert LazyHTML.attribute(btn, "data-t-ready") == [
             "Keep this page for use with no connection"
           ]

    assert html =~ "Go offline"
  end

  test "nothing for someone outside the roles offline mode is limited to" do
    Application.put_env(:phoenix_kit, :offline, enabled: true)

    # The roles setting has to be read as a value: a primed settings cache is
    # consulted before the database (or the update-mode short-circuit).
    if Application.get_env(:phoenix_kit, :test_repo_available, false),
      do: :ok = Sandbox.checkout(PhoenixKit.Test.Repo)

    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :settings})
    PhoenixKit.Cache.put(:settings, PhoenixKit.Offline.roles_setting_key(), "Editor")

    refute render_component(&AccountMenu.go_offline_item/1, id: "m-go", scope: nil) =~
             "data-pk-go-offline"

    refute render_component(&AccountMenu.offline_status/1, id: "m-st", scope: nil) =~
             "data-pk-offline-status"

    PhoenixKit.Cache.put(:settings, PhoenixKit.Offline.roles_setting_key(), ":all")

    assert render_component(&AccountMenu.go_offline_item/1, id: "m-go", scope: nil) =~
             "data-pk-go-offline"
  end

  test "nothing while offline mode is off" do
    Application.put_env(:phoenix_kit, :offline, enabled: false)

    refute render_component(&AccountMenu.go_offline_item/1, id: "m-go", scope: nil) =~
             "data-pk-go-offline"
  end
end
