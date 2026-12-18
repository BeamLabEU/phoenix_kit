defmodule PhoenixKitWeb.Components.AccountMenuGoOfflineTest do
  @moduledoc """
  "Go offline" in the account menus: shown while the site's offline mode is
  on, greyed out until a page that can work offline enables it in the
  browser (`phoenix_kit.js`).
  """
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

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

  test "rendered disabled, with the words the browser switches between" do
    Application.put_env(:phoenix_kit, :offline, enabled: true)
    html = render_component(&AccountMenu.go_offline_item/1, id: "m-go")
    doc = LazyHTML.from_fragment(html)

    assert [_] =
             doc |> LazyHTML.query("li#m-go[data-pk-go-offline].menu-disabled") |> Enum.to_list()

    [btn] = doc |> LazyHTML.query("li#m-go button") |> Enum.to_list()
    assert LazyHTML.attribute(btn, "disabled") != []
    assert LazyHTML.attribute(btn, "data-t-unavailable") == ["Not available on this page yet"]

    assert LazyHTML.attribute(btn, "data-t-ready") == [
             "Keep this page for use with no connection"
           ]

    assert html =~ "Go offline"
  end

  test "nothing while offline mode is off" do
    Application.put_env(:phoenix_kit, :offline, enabled: false)
    refute render_component(&AccountMenu.go_offline_item/1, id: "m-go") =~ "data-pk-go-offline"
  end
end
