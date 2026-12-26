defmodule PhoenixKitWeb.Live.Users.UserLibrariesUITest do
  @moduledoc """
  The pages of user libraries (V203): `/admin/libraries` (own and shared
  libraries, an Owner/Admin opening one with an audit entry), the media
  browser refusing an event that names another library's file, the
  profile's Media tab, and the User libraries card in Settings → Media.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.AuditLog.Entry
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Libraries, Quotas, VariantSets}
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.MediaBrowser
  alias PhoenixKitWeb.Components.MediaCanvasViewer
  alias PhoenixKitWeb.Live.Components.LibrarySettings

  setup do
    {:ok, _} = Settings.update_boolean_setting("storage_user_libraries_enabled", true)

    n = System.unique_integer([:positive])
    {:ok, role} = Roles.create_role(%{name: "Library users #{n}"})
    {:ok, _} = Permissions.grant_permission(role.uuid, "storage")
    {:ok, _} = Permissions.grant_permission(role.uuid, "storage.create_library")

    %{role: role}
  end

  defp user!(role \\ nil) do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "ul-ui-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    {:ok, user} = Auth.admin_confirm_user(user)
    if role, do: {:ok, _} = Roles.assign_role(user, role.name)
    Repo.get!(Auth.User, user.uuid)
  end

  defp scope(user), do: Scope.for_user(Repo.get!(Auth.User, user.uuid))

  defp library!(user, name) do
    {:ok, library} = Libraries.create_user_library(scope(user), %{"name" => name})
    library
  end

  defp media_role! do
    n = System.unique_integer([:positive])
    {:ok, role} = Roles.create_role(%{name: "Media holders #{n}"})
    {:ok, _} = Permissions.grant_permission(role.uuid, "media")
    # Seeing the site's files is `media.view_all`; a holder of `media` alone sees
    # only their own (`own_media_test.exs`). This role is the site editor.
    {:ok, _} = Permissions.grant_permission(role.uuid, "media.view_all")
    {:ok, _} = Permissions.grant_permission(role.uuid, "media.manage")
    role
  end

  defp stored!(user, name, library_uuid) do
    n = System.unique_integer([:positive])

    attrs = %{
      original_file_name: name,
      file_name: "f-#{n}.png",
      file_path: "x/#{n}.png",
      mime_type: "image/png",
      file_type: "image",
      ext: "png",
      file_checksum: Ecto.UUID.generate(),
      user_file_checksum: Ecto.UUID.generate(),
      size: 1,
      status: "active",
      user_uuid: user.uuid
    }

    attrs = if library_uuid, do: Map.put(attrs, :library_uuid, library_uuid), else: attrs
    {:ok, file} = Storage.create_file(attrs)
    file
  end

  describe "/admin/libraries" do
    test "lists the user's own and shared libraries", %{conn: conn, role: role} do
      owner = user!(role)
      mine = library!(owner, "My Photos")
      other = user!(role)
      shared = library!(other, "Family")
      {:ok, _} = Libraries.add_member(scope(other), shared, owner.email, "viewer")

      {:ok, _view, html} = live(log_in_user(conn, owner), Routes.path("/admin/libraries"))

      assert html =~ "My Photos"
      assert html =~ "Family"
      assert html =~ ~s(href="#{Routes.path("/admin/libraries/#{mine.slug}")}")
      assert html =~ ~s(href="#{Routes.path("/admin/libraries/#{shared.uuid}")}")
    end

    test "opens one's own library by slug; someone else's is not found", %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Holiday")

      {:ok, _view, html} =
        live(log_in_user(conn, owner), Routes.path("/admin/libraries/#{library.slug}"))

      assert html =~ "library-browser"

      stranger = user!(role)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(
                 log_in_user(build_conn(), stranger),
                 Routes.path("/admin/libraries/#{library.uuid}")
               )

      assert to == Routes.path("/admin/libraries")
    end

    test "an open library is named in the header, with a switcher over the viewer's libraries",
         %{conn: conn, role: role} do
      owner = user!(role)
      one = library!(owner, "Holiday")
      two = library!(owner, "Work")

      {:ok, view, html} =
        live(log_in_user(conn, owner), Routes.path("/admin/libraries/#{one.slug}"))

      assert html =~ "pk-title-switcher"
      refute html =~ "library-switcher-select"

      view |> element("#pk-title-switcher-list a", "Work") |> render_click()
      assert_patch(view, Routes.path("/admin/libraries/#{two.slug}"))
    end

    test "with a single library the header offers no switcher", %{conn: conn, role: role} do
      owner = user!(role)
      only = library!(owner, "Solo")

      {:ok, _view, html} =
        live(log_in_user(conn, owner), Routes.path("/admin/libraries/#{only.slug}"))

      refute html =~ "pk-title-switcher"
    end

    test "nothing while user libraries are off", %{conn: conn, role: role} do
      user = user!(role)
      {:ok, _} = Settings.update_boolean_setting("storage_user_libraries_enabled", false)

      assert {:error, {_kind, %{to: to}}} =
               live(log_in_user(conn, user), Routes.path("/admin/libraries"))

      assert to == Routes.path("/profile/settings")
    end

    test "an Admin sees other users' libraries below their own; a user does not",
         %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Someone Elses")
      {admin, _token} = create_admin_user()

      {:ok, _view, html} = live(log_in_user(conn, admin), Routes.path("/admin/libraries"))

      assert html =~ "libraries-others"
      assert html =~ "Someone Elses"
      assert html =~ owner.email
      assert html =~ ~s(href="#{Routes.path("/admin/libraries/#{library.uuid}")}")

      {:ok, _view, html} =
        live(log_in_user(build_conn(), user!(role)), Routes.path("/admin/libraries"))

      refute html =~ "Someone Elses"
    end

    test "an Admin opening a user's library is written to the audit log", %{
      conn: conn,
      role: role
    } do
      owner = user!(role)
      library = library!(owner, "Private")
      {admin, _token} = create_admin_user()

      {:ok, _view, html} =
        live(log_in_user(conn, admin), Routes.path("/admin/libraries/#{library.uuid}"))

      assert html =~ "library-browser"

      assert [entry] =
               Repo.all(
                 from(e in Entry,
                   where:
                     e.action == "storage.library_opened" and e.admin_user_uuid == ^admin.uuid
                 )
               )

      assert entry.target_user_uuid == owner.uuid
      assert entry.metadata["library_uuid"] == library.uuid
    end

    test "an Admin opening a user's library is told whose it is", %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Private")
      {admin, _token} = create_admin_user()

      {:ok, view, _html} =
        live(log_in_user(conn, admin), Routes.path("/admin/libraries/#{library.uuid}"))

      banner = view |> element("#library-admin-banner") |> render()
      assert banner =~ owner.email
      assert banner =~ "Private"
      assert page_title(view) =~ owner.email
    end

    test "the top of a library has one name in the tree and in the content", %{
      conn: conn,
      role: role
    } do
      owner = user!(role)
      library = library!(owner, "Names")

      {:ok, _view, html} =
        live(log_in_user(conn, owner), Routes.path("/admin/libraries/#{library.uuid}"))

      # Named once (the sidebar button and the heading), not a third time as a crumb.
      assert length(String.split(html, "Top level")) - 1 == 2
      refute html =~ "All Media"
      refute html =~ ~r/>\s*Root\s*</
    end

    test "the viewer links to the file's storage page for an admin, not for a viewer",
         %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Stored")

      {:ok, file} =
        Storage.create_file(%{
          original_file_name: "a.png",
          file_name: "a.png",
          file_path: "x/a.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: Ecto.UUID.generate(),
          user_file_checksum: Ecto.UUID.generate(),
          size: 1,
          status: "active",
          user_uuid: owner.uuid,
          library_uuid: library.uuid
        })

      storage = "/admin/media/#{file.uuid}/storage"
      page = Routes.path("/admin/libraries/#{library.uuid}") <> "?file=#{file.uuid}"
      {admin, _token} = create_admin_user()

      {:ok, _view, html} = live(log_in_user(conn, admin), page)
      assert html =~ storage

      # The owner holds `storage` but not `media.manage`: no link.
      {:ok, _view, html} = live(log_in_user(build_conn(), owner), page)
      refute html =~ storage
    end

    test "an open library follows the member's role: a promotion gives the tools, removal sends back",
         %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Family")
      member = user!(role)
      {:ok, _} = Libraries.add_member(scope(owner), library, member.email, "viewer")

      {:ok, view, _html} =
        live(log_in_user(conn, member), Routes.path("/admin/libraries/#{library.uuid}"))

      upload = ~s(#library-browser button[phx-click="toggle_upload"])
      refute has_element?(view, upload)

      {:ok, _} = Libraries.update_member_role(scope(owner), library, member.uuid, "contributor")
      assert has_element?(view, upload)

      # The browser's own check on an event must not undo the promotion either.
      render_click(element(view, upload <> ".btn-primary"))
      assert has_element?(view, upload)

      {:ok, _} = Libraries.update_member_role(scope(owner), library, member.uuid, "viewer")
      refute has_element?(view, upload)

      :ok = Libraries.remove_member(scope(owner), library, member.uuid)
      assert_patch(view, Routes.path("/admin/libraries"))
      assert render(view) =~ "no longer have access"
    end

    test "an owner opening their own library gets no admin banner", %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Mine")

      {:ok, view, html} =
        live(log_in_user(conn, owner), Routes.path("/admin/libraries/#{library.uuid}"))

      refute html =~ "library-admin-banner"
      refute has_element?(view, "#library-admin-banner")
    end
  end

  describe "the media browser inside a library" do
    test "the viewer offers drawing tools only to whom may edit the file", %{role: role} do
      owner = user!(role)
      library = library!(owner, "Drawn")
      file = stored!(owner, "a.png", library.uuid)

      contributor = user!(role)
      viewer = user!(role)
      {:ok, _} = Libraries.add_member(scope(owner), library, contributor.email, "contributor")
      {:ok, _} = Libraries.add_member(scope(owner), library, viewer.email, "viewer")

      can_annotate? = fn user ->
        # A canvas already there: the update only works out the assigns.
        socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, viewer_canvas: :built}}

        {:ok, socket} =
          MediaCanvasViewer.update(
            %{id: "v", file: %{file_uuid: file.uuid}, current_user: user, can_annotate: true},
            socket
          )

        socket.assigns.can_annotate
      end

      assert can_annotate?.(owner)
      # Someone else's file, and a viewer: the writes are refused, so no tools.
      refute can_annotate?.(contributor)
      refute can_annotate?.(viewer)
    end

    test "an event naming a file of another library is refused", %{role: role} do
      owner = user!(role)
      library = library!(owner, "Guarded")

      {:ok, media_file} =
        Storage.create_file(%{
          original_file_name: "a.png",
          file_name: "a.png",
          file_path: "x/a.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: Ecto.UUID.generate(),
          user_file_checksum: Ecto.UUID.generate(),
          size: 1,
          status: "active",
          user_uuid: owner.uuid
        })

      assert MediaBrowser.foreign_reference?(%{"file_uuid" => media_file.uuid}, library.uuid)

      assert MediaBrowser.foreign_reference?(
               %{"uuids" => ["not-a-uuid", media_file.uuid]},
               library.uuid
             )

      refute MediaBrowser.foreign_reference?(
               %{"file_uuid" => media_file.uuid},
               media_file.library_uuid
             )

      refute MediaBrowser.foreign_reference?(%{"name" => "x"}, library.uuid)
    end
  end

  describe "the profile's Media tab" do
    test "the libraries card needs storage and user libraries; the tab is for everyone", %{
      conn: conn,
      role: role
    } do
      user = user!(role)
      {:ok, _view, html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))
      assert html =~ "Create library"

      # The tab itself stopped being the gate when the annotation-tools
      # section moved onto it (that section applies to anyone who can open
      # the media viewer) — the card inside carries the gate now.
      plain = user!()

      {:ok, _view, html} =
        live(log_in_user(build_conn(), plain), Routes.path("/profile/settings/media"))

      assert html =~ "Annotation tools"
      refute html =~ "Create library"
      refute html =~ "profile-library-settings-create"
    end

    test "creates a library and adds a member", %{conn: conn, role: role} do
      user = user!(role)
      member = user!(role)

      {:ok, view, _html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      view |> element("#profile-library-settings-open-create") |> render_click()

      view
      |> form("#profile-library-settings-create", %{library: %{name: "From The Tab"}})
      |> render_submit()

      assert [%{library: library}] = Libraries.list_user_libraries(user.uuid)
      assert library.name == "From The Tab"

      view
      |> element("#library-row-#{library.uuid} button", "Members")
      |> render_click()

      html =
        view
        |> form("#profile-library-settings-add-member-#{library.uuid}", %{
          member: %{email: member.email, role: "contributor"}
        })
        |> render_submit()

      assert html =~ "Member added"
      assert html =~ member.email
      assert Libraries.role(library, member.uuid) == :contributor
    end

    test "the create dialog offers Private or Public only to someone who may publish", %{
      conn: conn,
      role: role
    } do
      {:ok, publisher_role} =
        Roles.create_role(%{name: "Publishers #{System.unique_integer([:positive])}"})

      for key <- ~w(storage storage.create_library storage.public_library),
          do: {:ok, _} = Permissions.grant_permission(publisher_role.uuid, key)

      {:ok, view, _html} =
        live(log_in_user(conn, user!(publisher_role)), Routes.path("/profile/settings/media"))

      html = view |> element("#profile-library-settings-open-create") |> render_click()
      assert html =~ "Who can see it"
      assert html =~ "Anyone in the world can browse everything in it"

      html =
        view
        |> form("#profile-library-settings-create", %{library: %{name: "G", visibility: "public"}})
        |> render_change()

      assert html =~ "public at once"

      {:ok, view, _html} =
        live(log_in_user(build_conn(), user!(role)), Routes.path("/profile/settings/media"))

      html = view |> element("#profile-library-settings-open-create") |> render_click()
      refute html =~ "Who can see it"
    end

    test "a public library is made and listed as Public; a spoofed request makes a private one",
         %{
           conn: conn,
           role: role
         } do
      {:ok, publisher_role} =
        Roles.create_role(%{name: "Publishers #{System.unique_integer([:positive])}"})

      for key <- ~w(storage storage.create_library storage.public_library),
          do: {:ok, _} = Permissions.grant_permission(publisher_role.uuid, key)

      publisher = user!(publisher_role)

      {:ok, view, _html} =
        live(log_in_user(conn, publisher), Routes.path("/profile/settings/media"))

      view |> element("#profile-library-settings-open-create") |> render_click()

      view
      |> form("#profile-library-settings-create", %{
        library: %{name: "Gallery", visibility: "public"}
      })
      |> render_submit()

      assert [%{library: gallery}] = Libraries.list_user_libraries(publisher.uuid)
      assert gallery.visibility == "site"
      assert Libraries.public?(gallery)
      assert render(view) =~ "Public"

      # Someone without the permission cannot get one by posting the field: the
      # dialog never sends it for them, and `Libraries` would refuse it anyway.
      plain = user!(role)

      {:ok, view, _html} =
        live(log_in_user(build_conn(), plain), Routes.path("/profile/settings/media"))

      view |> element("#profile-library-settings-open-create") |> render_click()

      view
      |> form("#profile-library-settings-create", %{library: %{name: "Sneaky"}})
      |> render_submit(%{library: %{name: "Sneaky", visibility: "public"}})

      assert [%{library: sneaky}] = Libraries.list_user_libraries(plain.uuid)
      assert sneaky.visibility == "private"
    end

    test "the libraries are a table: name with its Default badge, where it is stored, access", %{
      conn: conn,
      role: role
    } do
      {:ok, _} = Settings.update_setting("project_title", "Library Host")
      user = user!(role)
      first = library!(user, "First")
      second = library!(user, "Second")

      stored!(user, "visible.png", first.uuid)
      trashed = stored!(user, "trashed.png", first.uuid)

      Repo.update_all(from(f in Storage.File, where: f.uuid == ^trashed.uuid),
        set: [status: "trashed"]
      )

      managed = stored!(user, "managed.png", first.uuid)

      Repo.update_all(from(f in Storage.File, where: f.uuid == ^managed.uuid),
        set: [system_managed: true]
      )

      other = library!(user!(role), "Other user's library")
      stored!(user, "other.png", other.uuid)

      assert Libraries.content_stats([]) == %{}

      assert Libraries.content_stats([first.uuid, second.uuid]) == %{
               first.uuid => %{files: 1, bytes: 1},
               second.uuid => %{files: 0, bytes: 0}
             }

      {:ok, view, html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      assert html =~ "library-row-#{first.uuid}"
      assert html =~ "First"
      assert html =~ "Second"
      assert html =~ "Stored in"
      assert has_element?(view, "#library-row-#{first.uuid}", "Library Host's storage")
      first_row = view |> element("#library-row-#{first.uuid}") |> render()
      second_row = view |> element("#library-row-#{second.uuid}") |> render()
      assert first_row =~ "1 file"
      assert first_row =~ "1 B"
      assert second_row =~ "0 files"
      assert second_row =~ "0 B"
      refute html =~ "Other user&#39;s library"
      assert html =~ "Visibility"
      assert html =~ "Private"
      # The first library a user makes is their default.
      assert html =~ "Default"
      assert html =~ "You own 2 libraries (up to 10)"
      refute html =~ "My libraries"
    end

    test "without the media permission the site's Media is not listed; Create is still offered",
         %{
           conn: conn,
           role: role
         } do
      user = user!(role)
      media = Libraries.media_uuid()

      {:ok, view, html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      # A row they could neither open nor change would read as a library of theirs.
      refute has_element?(view, "#library-row-#{media}")
      refute html =~ "System"
      assert html =~ "You own 0 libraries (up to 10)"
      assert html =~ "No libraries yet. Create one"
      assert has_element?(view, "#profile-library-settings-open-create")
    end

    test "someone who may not make libraries is not told how many they own", %{conn: conn} do
      {:ok, _view, html} =
        live(log_in_user(conn, user!()), Routes.path("/profile/settings/media"))

      refute html =~ "You own"
      refute html =~ "Create library"
    end

    test "a holder of media can open Media from its row, read-only, with its size", %{conn: conn} do
      role = media_role!()
      {:ok, _} = Permissions.grant_permission(role.uuid, "storage")
      holder = user!(role)
      media = Libraries.media_uuid()

      {:ok, view, html} = live(log_in_user(conn, holder), Routes.path("/profile/settings/media"))

      assert html =~ "library-menu-#{media}"
      assert html =~ "/admin/media"
      assert html =~ "System"
      assert has_element?(view, "#library-row-#{media}", "file")
      # Nothing to manage on it: no rename, trash, members or renditions.
      refute has_element?(view, "#library-row-#{media} button", "Rename")
      refute has_element?(view, "#library-row-#{media} button", "Trash")
    end

    test "a restricted Media viewer sees the size of their own uploads", %{conn: conn, role: role} do
      {:ok, _} = Permissions.grant_permission(role.uuid, "media")
      holder = user!(role)
      media = Libraries.media_uuid()
      stored!(holder, "mine.png", media)
      stored!(user!(), "theirs.png", media)

      {:ok, view, _html} = live(log_in_user(conn, holder), Routes.path("/profile/settings/media"))

      row = view |> element("#library-row-#{media}") |> render()
      assert row =~ "1 file"
      assert row =~ "1 B"
      refute row =~ "2 files"
    end

    test "rename, make default and trash are in the row's menu; the trash can restore", %{
      conn: conn,
      role: role
    } do
      user = user!(role)
      first = library!(user, "First")
      second = library!(user, "Second")

      {:ok, view, _html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      # Rename opens a dialog.
      html =
        view |> element("#library-row-#{second.uuid} button", "Rename") |> render_click()

      assert html =~ "Rename library"

      html =
        view
        |> form("#profile-library-settings-rename-#{second.uuid}", %{name: "Renamed"})
        |> render_submit()

      assert html =~ "Library renamed"
      assert Libraries.get_library(second.uuid).name == "Renamed"
      refute html =~ "Rename library"

      # Make default.
      view |> element("#library-row-#{second.uuid} button", "Make default") |> render_click()
      assert Libraries.default_user_library(user.uuid).uuid == second.uuid

      # Trash, then restore.
      html = view |> element("#library-row-#{first.uuid} button", "Trash") |> render_click()
      assert html =~ "Library moved to the trash"
      assert %{trashed_at: %DateTime{}} = Libraries.get_library(first.uuid)
      refute has_element?(view, "#library-row-#{first.uuid}")
      assert has_element?(view, "#trashed-library-#{first.uuid}")

      view |> element("#trashed-library-#{first.uuid} button", "Restore") |> render_click()
      assert has_element?(view, "#library-row-#{first.uuid}")
    end

    test "the trash can delete a library permanently (review M11)", %{conn: conn, role: role} do
      start_supervised!(
        {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
      )

      user = user!(role)
      library = library!(user, "Gone for good")
      {:ok, _} = Libraries.trash_library(scope(user), library)

      {:ok, view, html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      # The trash is kept by default, and says the library still counts.
      assert html =~ "counts toward your storage until it is restored or deleted permanently"

      html =
        view
        |> element("#trashed-library-#{library.uuid}-purge", "Delete permanently")
        |> render_click()

      assert html =~ "is being deleted permanently"
      assert has_element?(view, "#trashed-library-#{library.uuid}-purging", "Being deleted")
      refute has_element?(view, "#trashed-library-#{library.uuid} button", "Restore")

      Oban.drain_queue(queue: :file_processing, with_scheduled: true, with_recursion: true)
      refute Libraries.get_library(library.uuid)
    end

    test "the owner picks a selectable variant set; others are not offered", %{
      conn: conn,
      role: role
    } do
      user = user!(role)
      library = library!(user, "Sized")
      n = System.unique_integer([:positive])
      {:ok, open} = VariantSets.create_variant_set(%{name: "Open #{n}", selectable: true})
      {:ok, hidden} = VariantSets.create_variant_set(%{name: "Hidden #{n}"})

      {:ok, view, html} = live(log_in_user(conn, user), Routes.path("/profile/settings/media"))

      # The renditions are chosen in a dialog, opened from the row's menu.
      refute html =~ open.name

      html =
        view
        |> element("#library-row-#{library.uuid} button", "Renditions")
        |> render_click()

      assert html =~ open.name
      refute html =~ hidden.name

      view
      |> form("#profile-library-settings-sizes-#{library.uuid}", %{set: open.uuid})
      |> render_change()

      assert Libraries.get_library(library.uuid).variant_set_uuid == open.uuid
    end

    test "a viewer cannot open the member list", %{role: role} do
      owner = user!(role)
      library = library!(owner, "Shared")
      viewer = user!(role)
      other = user!(role)
      {:ok, _} = Libraries.add_member(scope(owner), library, viewer.email, "viewer")
      {:ok, _} = Libraries.add_member(scope(owner), library, other.email, "contributor")

      {:ok, socket} =
        LibrarySettings.update(
          %{id: "profile-library-settings", scope: scope(viewer)},
          %Phoenix.LiveView.Socket{}
        )

      {:noreply, socket} =
        LibrarySettings.handle_event(
          "open_dialog",
          %{"kind" => "members", "uuid" => library.uuid},
          socket
        )

      assert socket.assigns.dialog == nil
      assert socket.assigns.members == []
    end
  end

  describe "site media" do
    test "a media holder does not see or open another user's library", %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Hidden")
      private = stored!(owner, "PRIVATE-LIBRARY-FILE", library.uuid)
      site = stored!(owner, "SITE-MEDIA-FILE", nil)

      media_role = media_role!()
      holder = user!(media_role)

      {:ok, _view, html} = live(log_in_user(conn, holder), Routes.path("/admin/media?view=all"))

      # The grid card does not print the filename; the file uuid is in the
      # card. The site file is there, the user-library file is not.
      assert html =~ site.uuid
      refute html =~ private.uuid

      {:ok, _view, html} =
        live(
          log_in_user(build_conn(), holder),
          Routes.path("/admin/media/#{private.uuid}/storage")
        )

      assert html =~ "File not found"
      refute html =~ "PRIVATE-LIBRARY-FILE"

      {admin, _token} = create_admin_user()

      {:ok, _view, html} =
        live(
          log_in_user(build_conn(), admin),
          Routes.path("/admin/media/#{private.uuid}/storage")
        )

      assert html =~ "PRIVATE-LIBRARY-FILE"
      refute html =~ "File not found"

      # The site file is still a normal storage page.
      {:ok, _view, html} =
        live(log_in_user(build_conn(), holder), Routes.path("/admin/media/#{site.uuid}/storage"))

      assert html =~ "SITE-MEDIA-FILE"
    end
  end

  describe "an Admin opening a user-library file's storage page" do
    test "is written to the audit log, once", %{conn: conn, role: role} do
      owner = user!(role)
      library = library!(owner, "Detail Audited")
      private = stored!(owner, "AUDITED-FILE", library.uuid)
      {admin, _token} = create_admin_user()

      {:ok, view, _html} =
        live(log_in_user(conn, admin), Routes.path("/admin/media/#{private.uuid}/storage"))

      _ = render(view)

      assert [entry] =
               Repo.all(
                 from(e in Entry,
                   where:
                     e.action == "storage.library_opened" and e.admin_user_uuid == ^admin.uuid
                 )
               )

      assert entry.metadata["file_uuid"] == private.uuid
      assert entry.target_user_uuid == owner.uuid
    end
  end

  describe "Settings → Media → Libraries" do
    test "turns user libraries off and lists them as metadata", %{conn: conn, role: role} do
      owner = user!(role)
      library!(owner, "Listed For Admins")
      {admin, _token} = create_admin_user()

      {:ok, view, html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/media"))
      assert html =~ "Listed For Admins"
      assert html =~ owner.email

      view
      |> form("#media-libraries-user-settings", %{
        user_libraries: %{enabled: "false", limit: "4", window_hours: "6"}
      })
      |> render_submit()

      refute Libraries.user_libraries_enabled?()
      assert Libraries.user_library_limit() == 4
    end

    test "sets how much storage each person may use, blank for no limit", %{conn: conn} do
      {admin, _token} = create_admin_user()
      {:ok, view, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/media"))

      view
      |> form("#media-libraries-user-settings", %{user_libraries: %{quota_mb: "1024"}})
      |> render_submit()

      assert Quotas.site_limit_mb() == 1024
      assert render(view) =~ ~s(value="1024")

      view
      |> form("#media-libraries-user-settings", %{user_libraries: %{quota_mb: ""}})
      |> render_submit()

      assert Quotas.site_limit_mb() == nil
    end

    # A number field takes "1e3", and a slip must not quietly lift the limit.
    test "a value that is no whole number keeps the limit", %{conn: conn} do
      {admin, _token} = create_admin_user()
      {:ok, view, _html} = live(log_in_user(conn, admin), Routes.path("/admin/settings/media"))

      view
      |> form("#media-libraries-user-settings", %{user_libraries: %{quota_mb: "1024"}})
      |> render_submit()

      for slip <- ["1e3", "1.5", "-5", "many"] do
        view
        |> form("#media-libraries-user-settings", %{user_libraries: %{quota_mb: slip}})
        |> render_submit()

        assert Quotas.site_limit_mb() == 1024
      end
    end
  end
end
