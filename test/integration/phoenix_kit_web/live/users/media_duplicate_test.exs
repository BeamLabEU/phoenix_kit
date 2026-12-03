defmodule PhoenixKitWeb.Live.Users.MediaDuplicateTest do
  @moduledoc """
  "Duplicate" on the Media page is the installation's choice
  (`config :phoenix_kit, media_allow_link: true`, read at runtime) and is offered
  only where the page does not restrict the viewer to their own files.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.FolderLink
  alias PhoenixKit.Modules.Storage.Libraries
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.{Auth, Permissions, Roles}
  alias PhoenixKit.Utils.Routes

  @menu ~s(#media-browser [phx-click="prepare_link_file"])
  @bar ~s(#media-browser [phx-click="show_link_modal"])

  setup do
    n = System.unique_integer([:positive])
    previous = Application.fetch_env(:phoenix_kit, :media_allow_link)
    Application.delete_env(:phoenix_kit, :media_allow_link)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :media_allow_link, value)
        :error -> Application.delete_env(:phoenix_kit, :media_allow_link)
      end
    end)

    {:ok, own} = Roles.create_role(%{name: "Dup own media #{n}"})
    {:ok, _} = Permissions.grant_permission(own.uuid, "media")

    {:ok, editors} = Roles.create_role(%{name: "Dup editors #{n}"})
    {:ok, _} = Permissions.grant_permission(editors.uuid, "media")
    {:ok, _} = Permissions.grant_permission(editors.uuid, "media.view_all")

    restricted = user!(own, "restricted")
    editor = user!(editors, "editor")
    {admin, _token} = create_admin_user()

    source = folder!("Source-#{n}", admin)
    target = folder!("Target-#{n}", admin)
    photo = file!("DUP-#{n}", restricted, source)

    %{
      restricted: restricted,
      editor: editor,
      admin: admin,
      source: source,
      target: target,
      photo: photo
    }
  end

  defp user!(role, tag) do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "media-dup-#{tag}-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    {:ok, _} = Roles.assign_role(user, role.name)
    Repo.get!(Auth.User, user.uuid)
  end

  defp folder!(name, creator) do
    {:ok, folder} = Storage.create_folder(%{name: name, user_uuid: creator.uuid})
    folder
  end

  defp file!(name, owner, folder) do
    n = System.unique_integer([:positive])

    {:ok, file} =
      Storage.create_file(%{
        original_file_name: name,
        file_name: "dup-#{n}.png",
        file_path: "x/dup-#{n}.png",
        mime_type: "image/png",
        file_type: "image",
        ext: "png",
        file_checksum: Ecto.UUID.generate(),
        user_file_checksum: Ecto.UUID.generate(),
        size: 1,
        status: "active",
        user_uuid: owner.uuid,
        folder_uuid: folder.uuid
      })

    file
  end

  defp open(conn, user, folder) do
    path = Routes.path("/admin/media?folder=#{folder.uuid}")
    {:ok, view, _html} = live(log_in_user(conn, user), path)
    view
  end

  defp browser(view), do: with_target(view, "#media-browser")

  defp select_file(view, file) do
    render_click(browser(view), "toggle_select_mode", %{})
    render_click(browser(view), "toggle_select", %{"file-uuid" => file.uuid})
  end

  defp file_card?(view, file),
    do: has_element?(view, ~s(#media-browser [phx-value-file-uuid="#{file.uuid}"]))

  defp links(file),
    do: Repo.all(from(l in FolderLink, where: l.file_uuid == ^file.uuid, select: l.folder_uuid))

  # What the page hands the browser.
  defp page_allow_link(view), do: :sys.get_state(view.pid).socket.assigns.allow_link

  defp assert_no_duplicate(view, file, target) do
    # The file is on screen, so an absent control is not an empty listing.
    assert file_card?(view, file)
    refute has_element?(view, @menu)

    select_file(view, file)
    assert has_element?(view, ~s(#media-browser [phx-click="download_selected"]))
    refute has_element?(view, @bar)

    for {event, params} <- [
          {"prepare_link_file", %{"file-uuid" => file.uuid}},
          {"link_selected_to_folder", %{"folder-uuid" => target.uuid}}
        ] do
      log = capture_log(fn -> render_click(browser(view), event, params) end)
      assert log =~ "#{event} refused — duplicating is off"
    end

    refute has_element?(view, "#media-browser-move-modal")
    assert links(file) == []
  end

  describe "without the option" do
    test "an Admin has no Duplicate", %{conn: conn} = ctx do
      view = open(conn, ctx.admin, ctx.source)
      assert_no_duplicate(view, ctx.photo, ctx.target)
    end

    test "only `true` turns it on", %{conn: conn} = ctx do
      Application.put_env(:phoenix_kit, :media_allow_link, "true")

      view = open(conn, ctx.admin, ctx.source)
      assert_no_duplicate(view, ctx.photo, ctx.target)
    end
  end

  describe "with the option on" do
    setup do
      Application.put_env(:phoenix_kit, :media_allow_link, true)
    end

    test "an Admin duplicates a file from the selection bar", %{conn: conn} = ctx do
      view = open(conn, ctx.admin, ctx.source)

      assert has_element?(view, @menu <> ~s([phx-value-file-uuid="#{ctx.photo.uuid}"]))

      select_file(view, ctx.photo)
      view |> element(@bar) |> render_click()

      view
      |> element(
        ~s(#media-browser dialog button[phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.target.uuid}"])
      )
      |> render_click()

      assert links(ctx.photo) == [ctx.target.uuid]
    end

    test "a holder of media.view_all has it in the menu and the bar", %{conn: conn} = ctx do
      view = open(conn, ctx.editor, ctx.source)

      assert has_element?(view, @menu <> ~s([phx-value-file-uuid="#{ctx.photo.uuid}"]))

      select_file(view, ctx.photo)
      assert has_element?(view, @bar)
    end

    test "a restricted viewer has none, even for their own file", %{conn: conn} = ctx do
      # A folder of the viewer's own as the target: no other gate stands between
      # the forged events and the link.
      own = folder!("Own-#{System.unique_integer([:positive])}", ctx.restricted)

      view = open(conn, ctx.restricted, ctx.source)
      assert_no_duplicate(view, ctx.photo, own)
      refute page_allow_link(view)
    end

    test "it follows the library on screen", %{conn: conn} = ctx do
      n = System.unique_integer([:positive])

      # "Only their own" holds for an Admin too, so the page restricts them here
      # and not in Media.
      {:ok, private} =
        Libraries.create_system_library(%{name: "Own only #{n}", slug: "own-only-#{n}"},
          hidden: true,
          media_listing: :own_only
        )

      private_path = Routes.path("/admin/media/library/#{private.slug}")
      media_path = Routes.path("/admin/media?folder=#{ctx.source.uuid}")

      {:ok, view, _html} = live(log_in_user(conn, ctx.admin), private_path)
      refute page_allow_link(view)

      render_patch(view, media_path)
      assert page_allow_link(view)
      assert has_element?(view, @menu <> ~s([phx-value-file-uuid="#{ctx.photo.uuid}"]))

      render_patch(view, private_path)
      refute page_allow_link(view)
      refute has_element?(view, @menu)
    end
  end
end
