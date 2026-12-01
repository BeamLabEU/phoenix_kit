defmodule PhoenixKitWeb.Components.MediaBrowserLinkTest do
  @moduledoc """
  `allow_link` on the media browser: "Duplicate" in a file's menu and in the
  selection bar opens the move dialog's folder tree, and the folder picked
  gets a link to the same file. Nothing is copied and the file keeps its home
  folder; removing it from the new folder removes only the link.

  Without the attribute the browser is as before: no control, and the events
  are refused. A picker never has it. Links are made inside the scope only,
  for the files the browser shows, and never for a trashed file.
  """

  use PhoenixKitWeb.ConnCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Modules.Storage.FolderLink
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Components.MediaBrowser

  @buckets_cache :phoenix_kit_buckets_cache

  defmodule Host do
    @moduledoc false
    use Phoenix.LiveView
    import Plug.Conn, only: []

    alias PhoenixKitWeb.Components.MediaBrowser

    def mount(_params, session, socket) do
      {:ok,
       socket
       |> assign(:phoenix_kit_current_user, session["user"])
       |> MediaBrowser.setup_uploads()
       |> assign(scope: session["scope"], opts: session["opts"] || %{})}
    end

    def render(assigns) do
      ~H"""
      <div>
        <.live_component
          module={MediaBrowser}
          id="files"
          scope_folder_id={@scope}
          picker={Map.get(@opts, :picker, false)}
          allow_link={Map.get(@opts, :allow_link, false)}
          folder_actions={Map.get(@opts, :folder_actions, true)}
          readonly={Map.get(@opts, :readonly, false)}
          parent_uploads={@uploads}
          phoenix_kit_current_user={@phoenix_kit_current_user}
        />
      </div>
      """
    end

    def handle_event("validate", _params, socket), do: {:noreply, socket}

    def handle_info({MediaBrowser, _, _} = msg, socket),
      do: MediaBrowser.handle_parent_info(msg, socket)

    def handle_info(_msg, socket), do: {:noreply, socket}
  end

  setup do
    :persistent_term.erase(@buckets_cache)
    n = System.unique_integer([:positive])
    root = Path.join(System.tmp_dir!(), "pk_link_#{n}")

    {:ok, _bucket} =
      Storage.create_bucket(%{
        name: "link-#{n}",
        provider: "local",
        endpoint: root,
        enabled: true,
        priority: 0
      })

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    on_exit(fn ->
      :persistent_term.erase(@buckets_cache)
      File.rm_rf(root)
    end)

    {:ok, user} =
      Auth.register_user(%{email: "link-#{n}@example.com", password: "ValidPassword123!"})

    Process.put(:owner_uuid, user.uuid)
    scope = folder!("Order")
    kitchen = folder!("Kitchen", scope)
    hall = folder!("Hall", scope)
    outside = folder!("Elsewhere")
    %{user: user, scope: scope, kitchen: kitchen, hall: hall, outside: outside}
  end

  defp folder!(name, parent \\ nil) do
    {:ok, folder} =
      Storage.create_folder(%{
        name: "#{name}-#{System.unique_integer([:positive])}",
        parent_uuid: parent && parent.uuid
      })

    folder
  end

  defp file!(folder, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct(
        %StorageFile{
          original_file_name: "plan-#{n}.png",
          file_name: "plan-#{n}.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: "link-#{n}",
          user_file_checksum: "link-u-#{n}",
          size: 1,
          status: "active",
          folder_uuid: folder && folder.uuid,
          user_uuid: Process.get(:owner_uuid)
        },
        attrs
      )
    )
  end

  defp open(conn, ctx, opts) do
    {:ok, view, _html} =
      live_isolated(conn, Host,
        session: %{"scope" => ctx.scope.uuid, "user" => ctx.user, "opts" => opts}
      )

    view
  end

  defp hook(view, event, params \\ %{}),
    do: view |> element("#files") |> render_hook(event, params)

  # The browser's flash (a component's `put_flash` is held in its own assigns).
  defp flash(view) do
    {components, _, _} = :sys.get_state(view.pid).components

    components
    |> Map.values()
    |> Enum.find_value("", fn
      {MediaBrowser, _id, assigns, _private, _prints} ->
        assigns.flash |> Map.values() |> Enum.join(" ")

      {MediaBrowser, assigns, _private, _prints} ->
        assigns.flash |> Map.values() |> Enum.join(" ")

      _ ->
        nil
    end)
  end

  defp home(file), do: Repo.get(StorageFile, file.uuid).folder_uuid

  defp links(file) do
    Repo.all(
      from(l in FolderLink,
        where: l.file_uuid == ^file.uuid,
        select: l.folder_uuid,
        order_by: l.folder_uuid
      )
    )
  end

  defp duplicate(view, file, folder_uuid) do
    hook(view, "prepare_link_file", %{"file-uuid" => file.uuid})
    hook(view, "link_selected_to_folder", %{"folder-uuid" => folder_uuid})
  end

  describe "without allow_link" do
    test "there is no Duplicate, and the events make no link", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{})

      refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
      refute has_element?(view, ~s(#files [phx-click="show_link_modal"]))

      log = capture_log(fn -> duplicate(view, a, ctx.kitchen.uuid) end)

      assert log =~ "duplicating is off"
      assert links(a) == []
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))
    end

    test "a picker never has it, whatever the host passes", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{picker: true, allow_link: true})

      refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
      capture_log(fn -> duplicate(view, a, ctx.kitchen.uuid) end)
      assert links(a) == []
    end

    test "the three events are writes and folder actions" do
      for event <- MediaBrowser.link_events() do
        assert event in MediaBrowser.write_events()
        assert event in MediaBrowser.folder_action_events()
      end
    end
  end

  describe "with allow_link" do
    test "a file's menu opens the folder tree, and the folder picked gets a link",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      view
      |> element(~s(#files [phx-click="prepare_link_file"][phx-value-file-uuid="#{a.uuid}"]))
      |> render_click()

      assert has_element?(
               view,
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.kitchen.uuid}"])
             )

      refute has_element?(view, ~s(#files .modal [phx-click="move_selected_to_folder"]))

      view
      |> element(
        ~s(#files .modal button[phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.kitchen.uuid}"])
      )
      |> render_click()

      assert links(a) == [ctx.kitchen.uuid]
      assert home(a) == ctx.scope.uuid
      assert flash(view) =~ "1 file duplicated"
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))

      # The file is shown in the folder it was linked into, and stays in its own.
      card = ~s(#files [phx-click="click_file"][phx-value-file-uuid="#{a.uuid}"])
      assert has_element?(view, card)

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.kitchen.uuid})
      assert has_element?(view, card)
    end

    test "the Move dialog still moves after a Duplicate was opened and closed",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})
      hook(view, "close_move_modal")
      hook(view, "prepare_move_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, ~s(#files .modal [phx-click="move_selected_to_folder"]))
      refute has_element?(view, ~s(#files .modal [phx-click="link_selected_to_folder"]))

      hook(view, "move_selected_to_folder", %{"folder-uuid" => ctx.hall.uuid})

      assert home(a) == ctx.hall.uuid
      assert links(a) == []
    end

    test "a second Duplicate into the same folder adds nothing", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, a, ctx.kitchen.uuid)
      duplicate(view, a, ctx.kitchen.uuid)

      assert links(a) == [ctx.kitchen.uuid]
      assert flash(view) =~ "Already in that folder"

      # Nor into the folder the file lives in.
      duplicate(view, a, ctx.scope.uuid)
      assert links(a) == [ctx.kitchen.uuid]
    end

    test "the top level of a scoped browser is the scope folder", %{conn: conn} = ctx do
      a = file!(ctx.kitchen)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.kitchen.uuid})
      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(
               view,
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid=""])
             )

      hook(view, "link_selected_to_folder", %{"folder-uuid" => ""})

      assert links(a) == [ctx.scope.uuid]
      assert home(a) == ctx.kitchen.uuid
    end

    test "the selection bar duplicates the files and leaves the folders",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      b = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => a.uuid})
      hook(view, "toggle_select", %{"file-uuid" => b.uuid})
      hook(view, "toggle_select_folder", %{"folder-uuid" => ctx.hall.uuid})

      view |> element(~s(#files [phx-click="show_link_modal"])) |> render_click()
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.kitchen.uuid})

      assert links(a) == [ctx.kitchen.uuid]
      assert links(b) == [ctx.kitchen.uuid]
      assert Storage.get_folder(ctx.hall.uuid).parent_uuid == ctx.scope.uuid
      assert flash(view) =~ "2 files duplicated"
    end

    test "removing the duplicate removes the link and keeps the file",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})
      duplicate(view, a, ctx.kitchen.uuid)

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.kitchen.uuid})
      hook(view, "delete_file", %{"file-uuid" => a.uuid})

      assert links(a) == []
      assert home(a) == ctx.scope.uuid
      assert Repo.get(StorageFile, a.uuid).status == "active"
    end
  end

  describe "what Duplicate refuses" do
    test "a folder outside the scope", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      capture_log(fn -> duplicate(view, a, ctx.outside.uuid) end)

      assert links(a) == []
      assert flash(view) =~ "Nothing was duplicated"
    end

    test "a file from outside the scope, put into the selection by hand",
         %{conn: conn} = ctx do
      stranger = file!(ctx.outside)
      view = open(conn, ctx, %{allow_link: true})

      capture_log(fn -> duplicate(view, stranger, ctx.kitchen.uuid) end)

      assert links(stranger) == []
    end

    test "a file shown in the scope through a link is duplicated like its own",
         %{conn: conn} = ctx do
      guest = file!(ctx.outside)
      {:ok, _} = Storage.attach_file_to_folder(guest, ctx.scope.uuid)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, guest, ctx.kitchen.uuid)

      assert links(guest) == Enum.sort([ctx.scope.uuid, ctx.kitchen.uuid])
      assert home(guest) == ctx.outside.uuid
    end

    test "a trashed file", %{conn: conn} = ctx do
      a = file!(ctx.scope, %{status: "trashed", trashed_at: DateTime.utc_now(:second)})
      view = open(conn, ctx, %{allow_link: true})

      capture_log(fn -> duplicate(view, a, ctx.kitchen.uuid) end)

      assert links(a) == []
    end

    test "a trashed folder", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      {:ok, _} = Storage.trash_folder(ctx.hall)
      view = open(conn, ctx, %{allow_link: true})

      capture_log(fn -> duplicate(view, a, ctx.hall.uuid) end)

      assert links(a) == []
    end

    test "a readonly browser, and one with folder actions off", %{conn: conn} = ctx do
      a = file!(ctx.scope)

      for opts <- [%{readonly: true}, %{folder_actions: false}] do
        view = open(conn, ctx, Map.put(opts, :allow_link, true))

        refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
        capture_log(fn -> duplicate(view, a, ctx.kitchen.uuid) end)
        assert links(a) == []
      end
    end

    test "an unscoped browser has no top-level target", %{conn: conn} = ctx do
      a = file!(ctx.scope)

      {:ok, view, _html} =
        live_isolated(conn, Host,
          session: %{"scope" => nil, "user" => ctx.user, "opts" => %{allow_link: true}}
        )

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      refute has_element?(
               view,
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid=""])
             )

      assert has_element?(
               view,
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.scope.uuid}"])
             )

      capture_log(fn -> hook(view, "link_selected_to_folder", %{"folder-uuid" => ""}) end)
      assert links(a) == []
    end
  end
end
