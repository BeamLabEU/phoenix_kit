defmodule PhoenixKitWeb.Live.Users.MediaStorageTest do
  @moduledoc """
  A file's storage page (`/admin/media/:file_uuid/storage`) and the old address
  that now sends people to the media view: the header trail, the report, and the
  actions that need `media.manage`.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Modules.Storage.Libraries
  alias PhoenixKit.Utils.Routes

  setup %{conn: conn} do
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user), user: user}
  end

  defp image!(user, attrs \\ []) do
    n = System.unique_integer([:positive])

    file =
      Repo.insert!(
        struct!(
          %StorageFile{
            original_file_name: "IMG_#{n}.jpeg",
            file_name: "IMG_#{n}.jpeg",
            mime_type: "image/jpeg",
            file_type: "image",
            ext: "jpeg",
            file_checksum: "sha256:storage-#{n}",
            user_file_checksum: "user-sha256:storage-#{n}",
            size: 2048,
            width: 800,
            height: 600,
            status: "active",
            user_uuid: user.uuid
          },
          attrs
        )
      )

    Repo.insert!(%Storage.FileInstance{
      file_uuid: file.uuid,
      variant_name: "original",
      file_name: "IMG_#{n}.jpeg",
      mime_type: "image/jpeg",
      ext: "jpeg",
      checksum: "sha256:storage-#{n}",
      size: 2048,
      width: 800,
      height: 600,
      processing_status: "completed"
    })

    file
  end

  defp storage_path(file), do: Routes.path("/admin/media/#{file.uuid}/storage")

  describe "the page" do
    test "shows the file, its checksum and the renditions it should have", %{
      conn: conn,
      user: user
    } do
      file = image!(user)
      {:ok, view, html} = live(conn, storage_path(file))

      assert html =~ file.original_file_name
      assert html =~ file.file_checksum
      assert has_element?(view, "#rendition-original")
      # The Default set asks for a thumbnail this file does not have.
      assert has_element?(view, "#rendition-thumbnail")
      assert html =~ "Missing"
      assert html =~ "Open in media view"
    end

    test "each rendition can be opened in a new tab as well as downloaded", %{
      conn: conn,
      user: user
    } do
      file = image!(user)
      {:ok, _view, html} = live(conn, storage_path(file))

      row = html |> Floki.parse_document!() |> Floki.find("#rendition-original")
      [view] = Floki.find(row, ~s(a[aria-label="View"]))
      [download] = Floki.find(row, ~s(a[aria-label="Download"]))

      [href] = Floki.attribute(view, "href")
      [saves] = Floki.attribute(download, "href")

      assert href =~ "/file/#{file.uuid}/original"
      refute href =~ "dl=1"
      assert Floki.attribute(view, "target") == ["_blank"]
      assert Floki.attribute(view, "rel") == ["noopener"]
      assert saves == href <> "&dl=1" or saves == href <> "?dl=1"
    end

    test "names the library and both profiles, and whether the file is up to date", %{
      conn: conn,
      user: user
    } do
      file = image!(user)
      {:ok, view, _html} = live(conn, storage_path(file))

      assert has_element?(view, "#placement-library", "Media")
      assert has_element?(view, "#placement-profile", "Default")
      assert has_element?(view, "#placement-set", "Default")
      # Never placed (no stamps) is the Default at revision 1.
      assert has_element?(view, "#placement-profile .badge-success", "Up to date")

      Repo.update_all(
        from(f in StorageFile, where: f.uuid == ^file.uuid),
        set: [placed_revision: 0]
      )

      {:ok, view, _html} = live(conn, storage_path(file))
      assert has_element?(view, "#placement-profile .badge-warning", "Not up to date")
    end

    test "the header: Media, the file in the media view, Storage", %{conn: conn, user: user} do
      file = image!(user)
      {:ok, _view, html} = live(conn, storage_path(file))

      assert html =~ ~s(href="#{Routes.path("/admin/media")}")
      assert html =~ ~s(href="#{Routes.path("/admin/media")}?file=#{file.uuid}")
      refute html =~ "Media Detail"
    end

    test "a file of another site library has its library between", %{conn: conn, user: user} do
      n = System.unique_integer([:positive])

      {:ok, library} =
        Libraries.create_system_library(%{"name" => "Holiday #{n}", "slug" => "holiday-#{n}"})

      file = image!(user, library_uuid: library.uuid)
      {:ok, _view, html} = live(conn, storage_path(file))

      assert html =~ "Holiday #{n}"
      assert html =~ ~s(href="#{Routes.path("/admin/media/library/holiday-#{n}")}")
    end

    test "a file that is not there says so", %{conn: conn} do
      {:ok, _view, html} = live(conn, Routes.path("/admin/media/#{Ecto.UUID.generate()}/storage"))
      assert html =~ "File not found"
    end

    test "Verify reports a copy no bucket holds", %{conn: conn, user: user} do
      file = image!(user)
      {:ok, view, _html} = live(conn, storage_path(file))

      view |> element("button[phx-click=verify]") |> render_click()
      html = render_async(view, 5_000)

      assert html =~ "Verification"
      assert html =~ "Not stored anywhere"
      assert html =~ "No copy"
      assert html =~ "Verify renditions"
    end

    test "Verify says in words why a copy could not be read", %{conn: conn, user: user} do
      file = image!(user)
      root = Path.join(System.tmp_dir!(), "pk_unreadable_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(root) end)
      # A folder where the object should be: it exists, and cannot be copied.
      # The extension is the uploader's, so a key can hold a line break.
      key = "k/original.jp\neg"
      File.mkdir_p!(Path.join(root, key))

      {:ok, bucket} =
        Storage.create_bucket(%{
          name: "unreadable-#{System.unique_integer([:positive])}",
          provider: "local",
          endpoint: root,
          enabled: true,
          priority: 0
        })

      instance = Repo.get_by!(Storage.FileInstance, file_uuid: file.uuid)

      Repo.insert!(%Storage.FileLocation{
        path: key,
        status: "active",
        priority: 0,
        file_instance_uuid: instance.uuid,
        bucket_uuid: bucket.uuid
      })

      {:ok, view, _html} = live(conn, storage_path(file))

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          view |> element("button[phx-click=verify]") |> render_click()
          html = render_async(view, 5_000)

          assert html =~ "Could not read"
          assert html =~ ~s(title="the storage reported an error")
          refute html =~ "Failed to copy file"
        end)

      assert log =~ "could not be read"
      assert log =~ ":eisdir"
      assert log =~ inspect(key)
      refute log =~ key
    end

    test "Verify says a bucket that cannot answer was not checked", %{conn: conn, user: user} do
      file = image!(user)
      root = Path.join(System.tmp_dir!(), "pk_unchecked_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(root) end)
      # A file where the bucket's folder should be: it cannot say what it holds.
      File.write!(root, "not a folder")

      {:ok, bucket} =
        Storage.create_bucket(%{
          name: "unchecked-#{System.unique_integer([:positive])}",
          provider: "local",
          endpoint: root,
          enabled: true,
          priority: 0
        })

      instance = Repo.get_by!(Storage.FileInstance, file_uuid: file.uuid)

      Repo.insert!(%Storage.FileLocation{
        path: instance.file_name,
        status: "active",
        priority: 0,
        file_instance_uuid: instance.uuid,
        bucket_uuid: bucket.uuid
      })

      # A second copy on the same bucket, unchecked for the same reason.
      size =
        Repo.insert!(%Storage.FileInstance{
          file_uuid: file.uuid,
          variant_name: "thumbnail",
          file_name: instance.file_name <> ".thumb",
          mime_type: "image/jpeg",
          ext: "jpg",
          checksum: "x",
          size: 1,
          processing_status: "completed"
        })

      Repo.insert!(%Storage.FileLocation{
        path: size.file_name,
        status: "active",
        priority: 0,
        file_instance_uuid: size.uuid,
        bucket_uuid: bucket.uuid
      })

      {:ok, view, _html} = live(conn, storage_path(file))

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          view |> element("button[phx-click=verify]") |> render_click()
          html = render_async(view, 5_000)

          # Said in the page, not only on hover, and once for the bucket.
          assert [_, _] = String.split(html, ~s(data-role="unchecked-reason"))

          assert has_element?(
                   view,
                   ~s([id="verification-#{bucket.name}"] p[data-role="unchecked-reason"]),
                   "Could not check: the folder's path is a file, not a folder"
                 )

          # Nothing is known to be wrong there.
          state = ~s([id="verification-#{bucket.name}"] span[data-role="group-state"])
          assert has_element?(view, state <> ".badge-warning", "Could not check")
          refute has_element?(view, state, "Needs attention")

          assert html =~ "Could not check"
          assert html =~ ~s(title="the folder&#39;s path is a file, not a folder")
          refute html =~ "Not in bucket"
        end)

      assert log =~ "not_a_folder"
    end
  end

  describe "Fix all issues" do
    setup do
      start_supervised!({Task.Supervisor, name: PhoenixKit.TaskSupervisor})
      :ok
    end

    test "reports what it could not fix: an original no bucket holds", %{conn: conn, user: user} do
      file = image!(user)
      {:ok, view, html} = live(conn, storage_path(file))

      assert html =~ "Fix all issues"
      refute html =~ "Make what is missing"

      view |> element("button[phx-click=fix]") |> render_click()
      html = render_async(view, 5_000)

      assert has_element?(view, "#repair-report")
      assert html =~ "No good copy exists anywhere"
      assert html =~ "Verification"
    end

    test "a busy file reports a retryable error and leaves the page usable", ctx do
      file = image!(ctx.user)
      until = NaiveDateTime.utc_now() |> NaiveDateTime.add(300) |> NaiveDateTime.truncate(:second)

      # Another reconciler's lease on the file (V228).
      Repo.update_all(from(f in StorageFile, where: f.uuid == ^file.uuid),
        set: [reconcile_lock_token: Ecto.UUID.generate(), reconcile_locked_until: until]
      )

      {:ok, view, _html} = live(ctx.conn, storage_path(file))
      view |> element("button[phx-click=fix]") |> render_click()
      assert render_async(view, 5_000) =~ "Something is already running."
      refute has_element?(view, "button[phx-click=fix][disabled]")
    end
  end

  describe "verification_groups/2" do
    alias PhoenixKitWeb.Live.Users.MediaStorage

    defp result(name, bucket, result),
      do: %{name: name, bucket: bucket, path: "k/#{name}", result: result}

    test "groups by bucket, problems first, and names a profile bucket that holds nothing" do
      good = %{uuid: "b-good", name: "Local", provider: "local"}
      bad = %{uuid: "b-bad", name: "Cloud", provider: "s3"}

      groups =
        MediaStorage.verification_groups(
          [
            result("original", good, :ok),
            result("thumbnail", good, :ok),
            result("original", bad, :ok),
            result("thumbnail", bad, {:mismatch, "a", "b"}),
            result("medium", nil, :no_copy)
          ],
          [%{uuid: "b-good", name: "Local"}, %{uuid: "b-idle", name: "Spare"}]
        )

      assert [
               %{bucket: %{name: "Cloud"}, state: :problem, ok: 1, total: 2},
               %{bucket: %{name: "Local"}, state: :ok, ok: 2, total: 2},
               %{bucket: %{name: "Spare"}, state: :empty, total: 0},
               %{bucket: nil, state: :problem, total: 1}
             ] = groups

      # Within a group the problem comes before what is fine.
      assert [%{result: {:mismatch, _, _}}, %{result: :ok}] = hd(groups).rows
    end
  end

  describe "the old address" do
    test "sends a file to the media view, keeping an annotation", %{conn: conn, user: user} do
      file = image!(user)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, Routes.path("/admin/media/#{file.uuid}"))

      assert to == Routes.path("/admin/media") <> "?file=#{file.uuid}"

      annotation = Ecto.UUID.generate()

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, Routes.path("/admin/media/#{file.uuid}?annotation=#{annotation}"))

      assert to ==
               Routes.path("/admin/media") <> "?file=#{file.uuid}&annotation=#{annotation}"
    end

    test "a file that is gone lands on Media", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, Routes.path("/admin/media/#{Ecto.UUID.generate()}"))

      assert to == Routes.path("/admin/media")
    end
  end
end
