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
  alias PhoenixKit.Modules.Storage.Libraries
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.{Permissions, Roles}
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
        <div id="host-flash">{@flash |> Map.values() |> Enum.join(" ")}</div>
        <.live_component
          module={MediaBrowser}
          id="files"
          scope_folder_id={@scope}
          picker={Map.get(@opts, :picker, false)}
          allow_link={Map.get(@opts, :allow_link, false)}
          folder_actions={Map.get(@opts, :folder_actions, true)}
          readonly={Map.get(@opts, :readonly, false)}
          own_files_only={@opts[:own_files_only]}
          viewer_uuid={@opts[:viewer_uuid]}
          library_uuid={@opts[:library_uuid]}
          parent_uploads={@uploads}
          phoenix_kit_current_user={@phoenix_kit_current_user}
        />
      </div>
      """
    end

    def handle_event("validate", _params, socket), do: {:noreply, socket}

    def handle_info({MediaBrowser, _, _} = msg, socket),
      do: MediaBrowser.handle_parent_info(msg, socket)

    # The host changing its mind while the browser is open.
    def handle_info({:opts, opts}, socket), do: {:noreply, assign(socket, :opts, opts)}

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
    scope = folder!("Scope")
    alpha = folder!("Alpha", scope)
    beta = folder!("Beta", scope)
    outside = folder!("Outside")
    %{user: user, scope: scope, alpha: alpha, beta: beta, outside: outside}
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

  # Read the flash as the host page actually renders it.
  defp flash(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#host-flash")
    |> LazyHTML.text()
    |> String.trim()
  end

  defp other_user! do
    {:ok, user} =
      Auth.register_user(%{
        email: "link-other-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  # The view mode is a saved preference of the person (see the readonly suite).
  defp list_view!(user), do: view_mode!(user, "list")

  defp view_mode!(user, mode) do
    {:ok, updated} =
      Auth.update_user_custom_fields(
        user,
        Map.put(user.custom_fields || %{}, "media_view_mode", mode),
        ensure_definitions: false
      )

    updated
  end

  # An assign of the browser component, for state no element shows.
  defp browser_assign(view, key) do
    {components, _, _} = :sys.get_state(view.pid).components

    Enum.find_value(components, fn
      {_cid, {MediaBrowser, _id, assigns, _private, _prints}} -> {:ok, assigns[key]}
      _ -> nil
    end)
    |> then(fn {:ok, value} -> value end)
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

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => a.uuid})
      assert has_element?(view, ~s(#files [phx-click="show_move_modal"]))
      refute has_element?(view, ~s(#files [phx-click="show_link_modal"]))

      log =
        capture_log(fn ->
          hook(view, "show_link_modal")
          duplicate(view, a, ctx.alpha.uuid)
        end)

      assert log =~ "show_link_modal refused — duplicating is off"
      assert log =~ "link_selected_to_folder refused — duplicating is off"
      assert links(a) == []
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))
    end

    test "a picker never has it, whatever the host passes", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{picker: true, allow_link: true})

      refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
      capture_log(fn -> duplicate(view, a, ctx.alpha.uuid) end)
      assert links(a) == []
    end

    test "the three events are writes and folder actions" do
      for event <- MediaBrowser.link_events() do
        assert event in MediaBrowser.write_events()
        assert event in MediaBrowser.folder_action_events()
      end
    end

    test "the list view has no Duplicate either", %{conn: conn} = ctx do
      file!(ctx.scope)
      view = open(conn, %{ctx | user: list_view!(ctx.user)}, %{})

      assert has_element?(view, "#files table")
      refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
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
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.alpha.uuid}"])
             )

      refute has_element?(view, ~s(#files .modal [phx-click="move_selected_to_folder"]))

      view
      |> element(
        ~s(#files .modal button[phx-click="link_selected_to_folder"][phx-value-folder-uuid="#{ctx.alpha.uuid}"])
      )
      |> render_click()

      assert links(a) == [ctx.alpha.uuid]
      assert home(a) == ctx.scope.uuid
      assert flash(view) == "1 file duplicated as a link"
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))

      # The file is shown in the folder it was linked into, and stays in its own.
      card = ~s(#files [phx-click="click_file"][phx-value-file-uuid="#{a.uuid}"])
      assert has_element?(view, card)

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.alpha.uuid})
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

      hook(view, "move_selected_to_folder", %{"folder-uuid" => ctx.beta.uuid})

      assert home(a) == ctx.beta.uuid
      assert links(a) == []
      # A completed move resets the dialog's action to plain Move, as Cancel does.
      assert browser_assign(view, :move_action) == :move
    end

    test "a commit or tree event with no folder named is refused, not a crash",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})
      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})
      assert browser_assign(view, :show_move_modal)

      for event <- ["toggle_move_folder", "move_selected_to_folder", "link_selected_to_folder"] do
        assert capture_log(fn -> hook(view, event, %{}) end) =~ "no folder named"
      end

      # The view is alive and the dialog is still up, untouched.
      assert browser_assign(view, :show_move_modal)
      assert links(a) == []
      assert home(a) == ctx.scope.uuid
    end

    test "a second Duplicate into the same folder adds nothing", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, a, ctx.alpha.uuid)
      duplicate(view, a, ctx.alpha.uuid)

      assert links(a) == [ctx.alpha.uuid]
      assert flash(view) == "already in that folder: 1"

      # Nor into the folder the file lives in.
      duplicate(view, a, ctx.scope.uuid)
      assert links(a) == [ctx.alpha.uuid]
    end

    test "the top level of a scoped browser is the scope folder", %{conn: conn} = ctx do
      a = file!(ctx.alpha)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.alpha.uuid})
      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(
               view,
               ~s(#files .modal [phx-click="link_selected_to_folder"][phx-value-folder-uuid=""])
             )

      hook(view, "link_selected_to_folder", %{"folder-uuid" => ""})

      assert links(a) == [ctx.scope.uuid]
      assert home(a) == ctx.alpha.uuid
    end

    test "the selection bar duplicates the files and leaves the folders",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      b = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => a.uuid})
      hook(view, "toggle_select", %{"file-uuid" => b.uuid})
      hook(view, "toggle_select_folder", %{"folder-uuid" => ctx.beta.uuid})

      view |> element(~s(#files [phx-click="show_link_modal"])) |> render_click()
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})

      assert links(a) == [ctx.alpha.uuid]
      assert links(b) == [ctx.alpha.uuid]
      assert Storage.get_folder(ctx.beta.uuid).parent_uuid == ctx.scope.uuid
      assert flash(view) == "2 files duplicated as links"
    end

    test "the flash counts what was linked, what was there and what was not",
         %{conn: conn} = ctx do
      new = file!(ctx.scope)
      there = file!(ctx.alpha)
      trashed = file!(ctx.scope, %{status: "trashed", trashed_at: DateTime.utc_now(:second)})
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select_mode")
      for f <- [new, there, trashed], do: hook(view, "toggle_select", %{"file-uuid" => f.uuid})
      hook(view, "toggle_select", %{"file-uuid" => Ecto.UUID.generate()})
      hook(view, "show_link_modal")
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})

      assert links(new) == [ctx.alpha.uuid]
      assert links(there) == []
      assert links(trashed) == []

      assert flash(view) ==
               "1 file duplicated as a link; already in that folder: 1; not duplicated: 2"
    end

    test "the list view's menu has it too", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, %{ctx | user: list_view!(ctx.user)}, %{allow_link: true})

      assert has_element?(view, "#files table")

      view
      |> element(~s(#files [phx-click="prepare_link_file"][phx-value-file-uuid="#{a.uuid}"]))
      |> render_click()

      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})
      assert links(a) == [ctx.alpha.uuid]
    end

    test "the selection bar offers it for files, not for folders alone",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select_folder", %{"folder-uuid" => ctx.beta.uuid})
      assert has_element?(view, ~s(#files [phx-click="show_move_modal"]))
      refute has_element?(view, ~s(#files [phx-click="show_link_modal"]))

      hook(view, "show_link_modal")
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))

      hook(view, "toggle_select", %{"file-uuid" => a.uuid})
      assert has_element?(view, ~s(#files [phx-click="show_link_modal"]))
    end

    test "removing the duplicate removes the link and keeps the file",
         %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})
      duplicate(view, a, ctx.alpha.uuid)

      hook(view, "navigate_folder", %{"folder-uuid" => ctx.alpha.uuid})
      hook(view, "delete_file", %{"file-uuid" => a.uuid})

      assert links(a) == []
      assert home(a) == ctx.scope.uuid
      assert Repo.get(StorageFile, a.uuid).status == "active"
    end
  end

  describe "what Duplicate refuses" do
    test "an invalid file id leaves the folder dialog closed", %{conn: conn} = ctx do
      view = open(conn, ctx, %{allow_link: true})

      assert capture_log(fn -> hook(view, "prepare_link_file", %{"file-uuid" => "invalid"}) end) =~
               "invalid file uuid"

      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))
    end

    test "a forged malformed id in the selection is refused at the door, the rest still links",
         %{conn: conn} = ctx do
      new = file!(ctx.alpha)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select", %{"file-uuid" => new.uuid})

      # A selection is client state: a malformed id must never reach the
      # query that loads it (it would raise in the UUID dump).
      assert capture_log(fn -> hook(view, "toggle_select", %{"file-uuid" => "not-a-uuid"}) end) =~
               "invalid file uuid"

      hook(view, "show_link_modal")
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.beta.uuid})

      assert links(new) == [ctx.beta.uuid]
      assert flash(view) == "1 file duplicated as a link"
    end

    test "toggle_select with only a malformed id opens nothing", %{conn: conn} = ctx do
      view = open(conn, ctx, %{allow_link: true})

      assert capture_log(fn -> hook(view, "toggle_select", %{"file-uuid" => "not-a-uuid"}) end) =~
               "invalid file uuid"

      hook(view, "show_link_modal")
      refute has_element?(view, ~s(#files [phx-click="link_selected_to_folder"]))
    end

    test "a click in selection mode casts the id as toggle_select does", %{conn: conn} = ctx do
      new = file!(ctx.alpha)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "toggle_select_mode")

      # `click_file` is the other door into the selection: a malformed id is
      # refused, and another spelling of a real one is stored once, canonical.
      assert capture_log(fn -> hook(view, "click_file", %{"file-uuid" => "not-a-uuid"}) end) =~
               "invalid file uuid"

      hook(view, "click_file", %{"file-uuid" => String.upcase(new.uuid)})

      # Reads the selection straight into a query; it raised on the bad id.
      hook(view, "download_selected")

      hook(view, "show_link_modal")
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.beta.uuid})

      assert links(new) == [ctx.beta.uuid]
      assert flash(view) == "1 file duplicated as a link"
    end

    test "prepare_move_file refuses a malformed id too", %{conn: conn} = ctx do
      view = open(conn, ctx, %{allow_link: true})

      assert capture_log(fn ->
               hook(view, "prepare_move_file", %{"file-uuid" => "not-a-uuid"})
             end) =~ "invalid file uuid"

      refute has_element?(view, ~s(#files [phx-click="move_selected_to_folder"]))
    end

    test "a folder outside the scope", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      log = capture_log(fn -> duplicate(view, a, ctx.outside.uuid) end)

      assert log =~ "link_selected_to_folder refused — not a live folder of the scope"
      assert links(a) == []
      assert flash(view) == "Nothing was duplicated"
    end

    test "a target that is not a uuid, in an unscoped browser too", %{conn: conn} = ctx do
      a = file!(ctx.scope)

      for scope <- [ctx.scope, nil] do
        view = open(conn, %{ctx | scope: scope || %{uuid: nil}}, %{allow_link: true})

        log = capture_log(fn -> duplicate(view, a, "abc") end)

        assert log =~ "not a live folder of the scope"
        assert links(a) == []
      end
    end

    test "the file's own folder, however its uuid is written", %{conn: conn} = ctx do
      a = file!(ctx.alpha)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, a, String.upcase(ctx.alpha.uuid))

      assert links(a) == []
      assert flash(view) == "already in that folder: 1"
    end

    test "a file with no home folder: the target would become its home, not hold a link",
         %{conn: conn} = ctx do
      homeless = file!(nil)
      view = open(conn, %{ctx | scope: %{uuid: nil}}, %{allow_link: true})

      # Listed at the top level, with a menu, but with no Duplicate in it.
      assert has_element?(
               view,
               ~s(#files [phx-click="prepare_move_file"][phx-value-file-uuid="#{homeless.uuid}"])
             )

      refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))

      duplicate(view, homeless, ctx.alpha.uuid)

      assert links(homeless) == []
      assert is_nil(home(homeless))
      assert flash(view) == "not duplicated: 1"
    end

    test "a system-managed file", %{conn: conn} = ctx do
      hidden = file!(ctx.scope, %{system_managed: true})
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, hidden, ctx.alpha.uuid)

      assert links(hidden) == []
      assert home(hidden) == ctx.scope.uuid
    end

    test "a file whose only link into the scope is in a trashed folder",
         %{conn: conn} = ctx do
      guest = file!(ctx.outside)
      {:ok, _} = Storage.attach_file_to_folder(guest, ctx.beta.uuid)
      {:ok, _} = Storage.trash_folder(Storage.get_folder(ctx.beta.uuid))
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, guest, ctx.alpha.uuid)

      assert links(guest) == [ctx.beta.uuid]
    end

    test "a file from outside the scope, put into the selection by hand",
         %{conn: conn} = ctx do
      stranger = file!(ctx.outside)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, stranger, ctx.alpha.uuid)

      assert links(stranger) == []
      assert flash(view) == "not duplicated: 1"
    end

    test "a file shown in the scope through a link is duplicated like its own",
         %{conn: conn} = ctx do
      guest = file!(ctx.outside)
      {:ok, _} = Storage.attach_file_to_folder(guest, ctx.scope.uuid)
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, guest, ctx.alpha.uuid)

      assert links(guest) == Enum.sort([ctx.scope.uuid, ctx.alpha.uuid])
      assert home(guest) == ctx.outside.uuid
    end

    test "a trashed file", %{conn: conn} = ctx do
      a = file!(ctx.scope, %{status: "trashed", trashed_at: DateTime.utc_now(:second)})
      view = open(conn, ctx, %{allow_link: true})

      duplicate(view, a, ctx.alpha.uuid)

      assert links(a) == []
      assert flash(view) == "not duplicated: 1"
    end

    test "a trashed folder", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      {:ok, _} = Storage.trash_folder(ctx.beta)
      view = open(conn, ctx, %{allow_link: true})

      log = capture_log(fn -> duplicate(view, a, ctx.beta.uuid) end)

      assert log =~ "not a live folder of the scope"
      assert links(a) == []
    end

    test "a readonly browser, and one with folder actions off", %{conn: conn} = ctx do
      a = file!(ctx.scope)

      for opts <- [%{readonly: true}, %{folder_actions: false}] do
        view = open(conn, ctx, Map.put(opts, :allow_link, true))

        refute has_element?(view, ~s(#files [phx-click="prepare_link_file"]))
        capture_log(fn -> duplicate(view, a, ctx.alpha.uuid) end)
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

  describe "the folder dialog" do
    @dialog ~s(#files dialog#files-move-modal[phx-hook="PkDialog"])
    @box ~s(#files-move-modal-box[phx-hook="PkResizable"])

    test "is a resizable dialog whose close event closes it", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      refute has_element?(view, "#files-move-modal")
      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, @dialog <> ~s([data-close-event="close_move_modal"]))
      # Nothing is typed there: Escape and the backdrop close it at once.
      refute has_element?(view, "#files-move-modal[data-close-guard]")
      assert has_element?(view, "#{@dialog} #{@box}")
      assert has_element?(view, "#files-move-modal-title", "Duplicate 1 file to folder")

      # What PkDialog pushes on Escape and on the backdrop is that event name.
      hook(view, "close_move_modal")
      refute has_element?(view, "#files-move-modal")
    end

    test "Move opens the same dialog, and its Cancel closes it", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{})

      hook(view, "prepare_move_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, @dialog)
      assert has_element?(view, "#files-move-modal-title", "Move 1 item to folder")

      view |> element(~s(#{@box} button[phx-click="close_move_modal"])) |> render_click()
      refute has_element?(view, "#files-move-modal")
    end

    test "starts on Cancel, so a stray Enter picks no folder", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, ~s(#{@box} button[autofocus][phx-click="close_move_modal"]))
    end

    test "says so when there is no folder to duplicate into", %{conn: conn} = ctx do
      n = System.unique_integer([:positive])
      {:ok, empty} = Libraries.create_system_library(%{name: "Empty #{n}"})
      a = file!(nil, %{library_uuid: empty.uuid})

      view =
        open(conn, %{ctx | scope: %{uuid: nil}}, %{allow_link: true, library_uuid: empty.uuid})

      notice = "#files-move-no-folders"

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})
      assert has_element?(view, notice, "No folders yet")

      # Move has the top level to go to, so there is something to pick.
      hook(view, "close_move_modal")
      hook(view, "prepare_move_file", %{"file-uuid" => a.uuid})
      refute has_element?(view, notice)
    end

    test "has no such notice when there are folders", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, %{ctx | scope: %{uuid: nil}}, %{allow_link: true})

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, "#files-move-modal")
      refute has_element?(view, "#files-move-no-folders")
    end

    test "a scoped browser with no subfolders still offers the scope folder and hides the notice",
         %{conn: conn} = ctx do
      empty_scope = folder!("EmptyScope")
      a = file!(empty_scope)
      view = open(conn, %{ctx | scope: empty_scope}, %{allow_link: true})

      hook(view, "prepare_link_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, "#files-move-modal")
      refute has_element?(view, "#files-move-no-folders")

      assert has_element?(
               view,
               ~s(#files-move-modal button[phx-click="link_selected_to_folder"][phx-value-folder-uuid=""])
             )
    end

    test "a picker's Move opens it too", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{picker: true})

      hook(view, "prepare_move_file", %{"file-uuid" => a.uuid})

      assert has_element?(view, "#{@dialog} #{@box}")
      assert has_element?(view, ~s(#{@box} [phx-click="move_selected_to_folder"]))
    end

    test "while it is open Escape is the dialog's, not select mode's", %{conn: conn} = ctx do
      a = file!(ctx.scope)
      view = open(conn, ctx, %{allow_link: true})
      exit_binding = ~s(#files[phx-window-keydown="exit_select_mode"])

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => a.uuid})
      assert has_element?(view, exit_binding)

      hook(view, "show_link_modal")
      refute has_element?(view, exit_binding)

      # Closed, the selection is still there and Escape leaves select mode again.
      hook(view, "close_move_modal")
      assert has_element?(view, exit_binding)
      assert has_element?(view, ~s(#files [phx-click="show_link_modal"]))
    end
  end

  describe "the stacks view" do
    defp stack_menu(view, file),
      do:
        has_element?(
          view,
          ~s(#files [phx-click="prepare_link_file"][phx-value-file-uuid="#{file.uuid}"])
        )

    defp move_menu?(view, file),
      do:
        has_element?(
          view,
          ~s(#files [phx-click="prepare_move_file"][phx-value-file-uuid="#{file.uuid}"])
        )

    test "has Duplicate on an open stack's files and on the loose ones", %{conn: conn} = ctx do
      loose = file!(ctx.scope)
      stacked = file!(ctx.alpha)
      view = open(conn, %{ctx | user: view_mode!(ctx.user, "stacks")}, %{allow_link: true})

      hook(view, "toggle_stack_expand", %{"folder-uuid" => ctx.alpha.uuid})
      assert has_element?(view, ~s(#files [data-stack-folder="#{ctx.alpha.uuid}"]))

      assert stack_menu(view, loose)
      assert stack_menu(view, stacked)

      view
      |> element(
        ~s(#files [phx-click="prepare_link_file"][phx-value-file-uuid="#{stacked.uuid}"])
      )
      |> render_click()

      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.beta.uuid})
      assert links(stacked) == [ctx.beta.uuid]
    end

    test "has none without allow_link", %{conn: conn} = ctx do
      loose = file!(ctx.scope)
      stacked = file!(ctx.alpha)
      view = open(conn, %{ctx | user: view_mode!(ctx.user, "stacks")}, %{})

      hook(view, "toggle_stack_expand", %{"folder-uuid" => ctx.alpha.uuid})

      # The cards and their menus are there, Duplicate is not.
      for file <- [loose, stacked] do
        assert move_menu?(view, file)
        refute stack_menu(view, file)
      end
    end

    test "has none for a file with no home folder", %{conn: conn} = ctx do
      homeless = file!(nil)

      view =
        open(conn, %{ctx | user: view_mode!(ctx.user, "stacks"), scope: %{uuid: nil}}, %{
          allow_link: true
        })

      assert move_menu?(view, homeless)
      refute stack_menu(view, homeless)
    end
  end

  describe "a refused move or link closes the folder dialog" do
    # The reason is said in a flash, which a dialog in the top layer covers.
    setup ctx do
      other = other_user!()
      %{mine: file!(ctx.scope), theirs: file!(ctx.scope, %{user_uuid: other.uuid})}
    end

    test "a contributor's selection holding someone else's file", %{conn: conn} = ctx do
      for {open_event, commit} <- [
            {"show_link_modal", "link_selected_to_folder"},
            {"show_move_modal", "move_selected_to_folder"}
          ] do
        view = open(conn, ctx, %{allow_link: true, own_files_only: ctx.user.uuid})
        # "Select all" names no file, so it is how someone else's gets into a
        # contributor's selection: a click on it is refused.
        hook(view, "toggle_select_mode")
        hook(view, "select_all")
        assert MapSet.size(browser_assign(view, :selected_files)) == 2

        hook(view, open_event)
        assert browser_assign(view, :show_move_modal)

        capture_log(fn -> hook(view, commit, %{"folder-uuid" => ctx.alpha.uuid}) end)

        refute browser_assign(view, :show_move_modal)
        refute has_element?(view, "#files-move-modal")
        assert flash(view) == "You can only change files you uploaded"
        # In select mode the selection stays, as after Cancel.
        assert MapSet.size(browser_assign(view, :selected_files)) == 2
      end

      assert links(ctx.mine) == []
      assert links(ctx.theirs) == []
      assert home(ctx.mine) == ctx.scope.uuid
    end

    test "a restricted viewer's move into a folder they cannot see", %{conn: conn} = ctx do
      view = open(conn, ctx, %{viewer_uuid: ctx.user.uuid})
      hook(view, "prepare_move_file", %{"file-uuid" => ctx.mine.uuid})

      capture_log(fn ->
        hook(view, "move_selected_to_folder", %{"folder-uuid" => ctx.beta.uuid})
      end)

      refute browser_assign(view, :show_move_modal)
      assert flash(view) == "That is not yours"
      # Opened from a file's menu: the selection it made goes with the dialog.
      assert MapSet.size(browser_assign(view, :selected_files)) == 0
      assert home(ctx.mine) == ctx.scope.uuid
    end

    test "a target in a library the browser does not show", %{conn: conn} = ctx do
      n = System.unique_integer([:positive])

      {:ok, hidden} =
        Libraries.create_system_library(%{name: "Hidden #{n}", slug: "hidden-#{n}"}, hidden: true)

      {:ok, foreign} =
        Storage.create_folder(%{name: "Foreign #{n}", library_uuid: hidden.uuid})

      view = open(conn, ctx, %{allow_link: true})
      hook(view, "prepare_link_file", %{"file-uuid" => ctx.mine.uuid})

      capture_log(fn ->
        hook(view, "link_selected_to_folder", %{"folder-uuid" => foreign.uuid})
      end)

      refute browser_assign(view, :show_move_modal)
      assert flash(view) == "Folder not found"
      assert links(ctx.mine) == []
    end

    # The three refusals below have no flash of their own: they say why only
    # when they take the dialog away.

    test "the browser turned readonly while the dialog is open", %{conn: conn} = ctx do
      for {open_event, commit} <- [
            {"prepare_link_file", "link_selected_to_folder"},
            {"prepare_move_file", "move_selected_to_folder"}
          ] do
        view = open(conn, ctx, %{allow_link: true})
        hook(view, open_event, %{"file-uuid" => ctx.mine.uuid})
        host_opts(view, %{allow_link: true, readonly: true})
        assert browser_assign(view, :show_move_modal)

        log = capture_log(fn -> hook(view, commit, %{"folder-uuid" => ctx.alpha.uuid}) end)

        assert log =~ "#{commit} blocked — component is readonly"
        refute browser_assign(view, :show_move_modal)
        assert flash(view) == "That action is not available."
      end

      assert links(ctx.mine) == []
      assert home(ctx.mine) == ctx.scope.uuid
    end

    test "duplicating switched off while the dialog is open", %{conn: conn} = ctx do
      view = open(conn, ctx, %{allow_link: true})
      hook(view, "prepare_link_file", %{"file-uuid" => ctx.mine.uuid})
      host_opts(view, %{allow_link: false})
      assert browser_assign(view, :show_move_modal)

      log =
        capture_log(fn ->
          hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})
        end)

      assert log =~ "link_selected_to_folder refused — duplicating is off"
      refute browser_assign(view, :show_move_modal)
      assert flash(view) == "That action is not available."
      assert links(ctx.mine) == []
    end

    test "folder_actions switched off while the dialog is open", %{conn: conn} = ctx do
      for {open_event, commit} <- [
            {"prepare_link_file", "link_selected_to_folder"},
            {"prepare_move_file", "move_selected_to_folder"}
          ] do
        view = open(conn, ctx, %{allow_link: true})
        hook(view, open_event, %{"file-uuid" => ctx.mine.uuid})
        host_opts(view, %{allow_link: true, folder_actions: false})
        assert browser_assign(view, :show_move_modal)

        log = capture_log(fn -> hook(view, commit, %{"folder-uuid" => ctx.alpha.uuid}) end)

        assert log =~ "#{commit} refused — folder actions are off"
        refute browser_assign(view, :show_move_modal)
        assert flash(view) == "That action is not available."
      end

      assert links(ctx.mine) == []
      assert home(ctx.mine) == ctx.scope.uuid
    end

    test "access to the library removed while the dialog is open: Cancel still dismisses it",
         %{conn: conn} = ctx do
      shared = shared_library!(ctx.user)
      view = open(conn, %{ctx | scope: %{uuid: nil}}, shared.opts)
      hook(view, "prepare_link_file", %{"file-uuid" => shared.file.uuid})
      assert browser_assign(view, :show_move_modal)

      :ok = Libraries.remove_member(shared.owner_scope, shared.library, ctx.user.uuid)

      hook(view, "close_move_modal")

      refute browser_assign(view, :show_move_modal)
      refute has_element?(view, "#files-move-modal")
      assert browser_assign(view, :move_action) == :move
      assert flash(view) == ""
    end

    test "access to the library removed while the dialog is open", %{conn: conn} = ctx do
      for {open_event, commit} <- [
            {"prepare_link_file", "link_selected_to_folder"},
            {"prepare_move_file", "move_selected_to_folder"}
          ] do
        shared = shared_library!(ctx.user)
        view = open(conn, %{ctx | scope: %{uuid: nil}}, shared.opts)
        hook(view, open_event, %{"file-uuid" => shared.file.uuid})
        assert browser_assign(view, :show_move_modal)

        :ok = Libraries.remove_member(shared.owner_scope, shared.library, ctx.user.uuid)

        log = capture_log(fn -> hook(view, commit, %{"folder-uuid" => shared.target.uuid}) end)

        assert log =~ "#{commit} refused — library access was removed"
        refute browser_assign(view, :show_move_modal)
        assert flash(view) == "You no longer have access to that library"
        assert links(shared.file) == []
        assert home(shared.file) == shared.source.uuid
      end
    end

    test "a refusal with no dialog open adds no flash", %{conn: conn} = ctx do
      shared = shared_library!(ctx.user)
      view = open(conn, %{ctx | scope: %{uuid: nil}}, shared.opts)
      :ok = Libraries.remove_member(shared.owner_scope, shared.library, ctx.user.uuid)

      # An event that is no commit, and a commit with no dialog open.
      for event <- ["toggle_select_mode", "move_selected_to_folder"] do
        log = capture_log(fn -> hook(view, event, %{"folder-uuid" => shared.target.uuid}) end)

        assert log =~ "#{event} refused — library access was removed"
        assert flash(view) == ""
      end
    end
  end

  # What the host passes, changed on a mounted browser.
  defp host_opts(view, opts) do
    send(view.pid, {:opts, opts})
    render(view)
  end

  # Someone else's user library that `member` manages, with a file in one of its
  # two folders.
  defp shared_library!(member) do
    {:ok, _} = Settings.update_boolean_setting("storage_user_libraries_enabled", true)
    n = System.unique_integer([:positive])

    {:ok, role} = Roles.create_role(%{name: "Link library owners #{n}"})
    {:ok, _} = Permissions.grant_permission(role.uuid, "storage")
    {:ok, _} = Permissions.grant_permission(role.uuid, "storage.create_library")

    owner = other_user!()
    {:ok, _} = Roles.assign_role(owner, role.name)
    owner_scope = Scope.for_user(Repo.get!(PhoenixKit.Users.Auth.User, owner.uuid))

    {:ok, library} = Libraries.create_user_library(owner_scope, %{"name" => "Shared #{n}"})
    {:ok, _} = Libraries.add_member(owner_scope, library, member.email, "manager")

    {:ok, source} = Storage.create_folder(%{name: "Source #{n}", library_uuid: library.uuid})
    {:ok, target} = Storage.create_folder(%{name: "Target #{n}", library_uuid: library.uuid})

    %{
      library: library,
      owner_scope: owner_scope,
      source: source,
      target: target,
      file: file!(source, %{library_uuid: library.uuid}),
      opts: %{allow_link: true, library_uuid: library.uuid}
    }
  end

  describe "the gates a move has" do
    test "a contributor duplicates their own files, with someone else's folder selected",
         %{conn: conn} = ctx do
      mine = file!(ctx.scope)
      other = other_user!()
      theirs = file!(ctx.scope, %{user_uuid: other.uuid})
      file!(ctx.beta, %{user_uuid: other.uuid})
      view = open(conn, ctx, %{allow_link: true, own_files_only: ctx.user.uuid})

      # Their file: refused, alone or in a selection.
      capture_log(fn -> duplicate(view, theirs, ctx.alpha.uuid) end)
      assert links(theirs) == []

      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => mine.uuid})
      capture_log(fn -> hook(view, "toggle_select", %{"file-uuid" => theirs.uuid}) end)
      # A folder holding someone else's file is not touched by Duplicate, so
      # it does not stand in its way.
      hook(view, "toggle_select_folder", %{"folder-uuid" => ctx.beta.uuid})
      hook(view, "show_link_modal")
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})

      assert links(mine) == [ctx.alpha.uuid]
      assert links(theirs) == []
    end

    test "a selection holding someone else's file is refused whole for a contributor" do
      other = other_user!()
      mine = file!(nil)
      theirs = file!(nil, %{user_uuid: other.uuid})

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          id: "mb",
          flash: %{},
          allow_link: true,
          folder_actions: true,
          picker: false,
          readonly: false,
          library_uuid: nil,
          viewer_uuid: nil,
          scope_folder_id: nil,
          own_files_only: Process.get(:owner_uuid),
          selected_files: MapSet.new([mine.uuid, theirs.uuid]),
          selected_folders: MapSet.new()
        }
      }

      {{:noreply, socket}, log} =
        with_log(fn ->
          MediaBrowser.handle_event(
            "link_selected_to_folder",
            %{"folder-uuid" => Ecto.UUID.generate()},
            socket
          )
        end)

      assert log =~ "link_selected_to_folder refused"
      assert socket.assigns.flash["error"] == "You can only change files you uploaded"
      assert links(mine) == []
    end

    test "a restricted viewer duplicates their own file into a folder they see",
         %{conn: conn} = ctx do
      other = other_user!()
      mine = file!(ctx.scope)
      file!(ctx.alpha)
      theirs = file!(ctx.scope, %{user_uuid: other.uuid})
      unseen = folder!("Unseen", ctx.scope)
      file!(unseen, %{user_uuid: other.uuid})
      view = open(conn, ctx, %{allow_link: true, viewer_uuid: ctx.user.uuid})

      # Someone else's file, and a folder the viewer cannot see: refused.
      capture_log(fn -> duplicate(view, theirs, ctx.alpha.uuid) end)
      assert links(theirs) == []

      capture_log(fn -> duplicate(view, mine, unseen.uuid) end)
      assert links(mine) == []
      # The refused pick left the dialog open on that file: close it.
      hook(view, "close_move_modal")

      # Their own file, with a folder they did not create in the selection.
      hook(view, "toggle_select_mode")
      hook(view, "toggle_select", %{"file-uuid" => mine.uuid})
      hook(view, "toggle_select_folder", %{"folder-uuid" => ctx.alpha.uuid})
      hook(view, "show_link_modal")
      hook(view, "link_selected_to_folder", %{"folder-uuid" => ctx.alpha.uuid})

      assert links(mine) == [ctx.alpha.uuid]
    end
  end
end
