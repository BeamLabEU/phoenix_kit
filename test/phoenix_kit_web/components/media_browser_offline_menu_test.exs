defmodule PhoenixKitWeb.Components.MediaBrowserOfflineMenuTest do
  @moduledoc """
  Media offers a folder offline through the account menu's "Go offline"
  (`AccountMenu.go_offline_item/1`), not the folder menus: the browser renders
  the page's offline provider, ready while a folder is open. The folder menus
  hold the editing items only, behind `readonly` / `folder_actions`. The list
  names each folder for the "Offline" pill (`data-pk-folder-inline`), as the
  grid's cards do.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Components.MediaBrowser

  @edit_items ~w(start_rename_folder change_folder_color prepare_move_folder delete_folder)

  setup do
    saved = Application.get_env(:phoenix_kit, :offline)
    Application.put_env(:phoenix_kit, :offline, enabled: true)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:phoenix_kit, :offline, saved),
        else: Application.delete_env(:phoenix_kit, :offline)
    end)

    :ok
  end

  defp folder!(attrs \\ %{}) do
    {:ok, folder} =
      Storage.create_folder(Map.put_new(attrs, :name, "f#{System.unique_integer([:positive])}"))

    folder
  end

  defp user!(mode) do
    {:ok, user} =
      Auth.register_user(%{
        email: "offline-menu-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    {:ok, user} =
      Auth.update_user_custom_fields(user, %{"media_view_mode" => mode},
        ensure_definitions: false
      )

    user
  end

  defp render(mode, opts) do
    parent = folder!()
    sub = folder!(%{parent_uuid: parent.uuid})

    html =
      render_component(
        MediaBrowser,
        [
          id: "offline-menu-#{mode}",
          scope_folder_id: parent.uuid,
          phoenix_kit_current_user: user!(mode)
        ] ++ opts
      )

    {LazyHTML.from_fragment(html), sub}
  end

  defp has?(doc, selector), do: not Enum.empty?(LazyHTML.query(doc, selector))

  for mode <- ~w(grid list) do
    test "#{mode}: the folder menus offer nothing offline" do
      {doc, _sub} = render(unquote(mode), [])
      refute has?(doc, ~s([phx-click="offline_folder_open"]))
      assert has?(doc, ~s(button[phx-click="start_rename_folder"]))
    end

    test "#{mode}: read-only: no folder menu at all" do
      {doc, _sub} = render(unquote(mode), readonly: true)
      refute has?(doc, ~s([id*="folder-kebab"]))
      for event <- @edit_items, do: refute(has?(doc, ~s(button[phx-click="#{event}"])))
    end
  end

  test "the page's offline provider names the folder open, and only with offline on" do
    {doc, _sub} = render("grid", readonly: true)
    [prov] = LazyHTML.query(doc, "[data-pk-offline-provider]") |> Enum.to_list()
    assert LazyHTML.attribute(prov, "data-pk-offline-provider") == ["media-folder"]
    assert LazyHTML.attribute(prov, "data-pk-offline-browser") == ["offline-menu-grid"]

    case LazyHTML.attribute(prov, "data-pk-offline-ready") do
      ["true"] ->
        assert [<<_::binary-size(36)>>] = LazyHTML.attribute(prov, "data-pk-offline-folder")

      ["false"] ->
        assert LazyHTML.attribute(prov, "data-pk-offline-folder") in [[], [""]]
    end

    Application.put_env(:phoenix_kit, :offline, enabled: false)
    {doc, _sub} = render("grid", readonly: true)
    refute has?(doc, "[data-pk-offline-provider]")
  end

  test "the list names each folder for the Offline pill" do
    {doc, sub} = render("list", readonly: true)
    assert has?(doc, ~s([data-pk-folder-inline="#{sub.uuid}"]))
  end
end
