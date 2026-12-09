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

  defp pdf!(user, attrs \\ []) do
    image!(
      user,
      Keyword.merge(
        [
          original_file_name: "manual.pdf",
          file_name: "manual.pdf",
          mime_type: "application/pdf",
          file_type: "document",
          ext: "pdf",
          width: nil,
          height: nil
        ],
        attrs
      )
    )
  end

  defp preview!(file, name \\ "thumbnail", status \\ "completed") do
    Repo.insert!(%Storage.FileInstance{
      file_uuid: file.uuid,
      variant_name: name,
      file_name: "#{name}.jpg",
      mime_type: "image/jpeg",
      ext: "jpg",
      checksum: "sha256:#{name}-#{file.uuid}",
      size: 512,
      width: 150,
      height: 150,
      processing_status: status
    })
  end

  # Poppler is found through PATH, so the host's real state is replaced by a
  # PATH that holds either nothing or a `pdftoppm` that answers `-v`. Returns
  # the directory, so a test can "install" Poppler later with `install_poppler/1`.
  defp with_poppler(state) when state in [:missing, :present] do
    dir = Path.join(System.tmp_dir!(), "pk_poppler_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    if state == :present, do: install_poppler(dir)

    path = System.get_env("PATH")
    System.put_env("PATH", dir)

    on_exit(fn ->
      System.put_env("PATH", path)
      File.rm_rf(dir)
    end)

    dir
  end

  defp install_poppler(dir) do
    script = Path.join(dir, "pdftoppm")
    File.write!(script, "#!/bin/sh\necho 'pdftoppm version 24.02.0'\n")
    File.chmod!(script, 0o755)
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

  describe "PDF previews without Poppler" do
    test "a PDF with no previews on a host without Poppler says so", %{conn: conn, user: user} do
      with_poppler(:missing)
      {:ok, view, _html} = live(conn, storage_path(pdf!(user)))

      assert has_element?(view, "#poppler-missing", "pdftoppm")
      assert has_element?(view, "#poppler-missing", "poppler-utils")
      refute has_element?(view, "#poppler-missing", "Regenerate all")
    end

    test "a PDF that has a preview is not checked, so there is no warning", %{
      conn: conn,
      user: user
    } do
      with_poppler(:missing)
      file = pdf!(user)
      preview!(file)
      {:ok, view, _html} = live(conn, storage_path(file))

      refute has_element?(view, "#poppler-missing")
    end

    test "a preview that is not completed does not count", %{conn: conn, user: user} do
      with_poppler(:missing)
      file = pdf!(user)
      preview!(file, "thumbnail", "failed")
      {:ok, view, _html} = live(conn, storage_path(file))

      assert has_element?(view, "#poppler-missing")
    end

    test "a PDF with no previews shows no warning when Poppler is installed", %{
      conn: conn,
      user: user
    } do
      with_poppler(:present)
      {:ok, view, _html} = live(conn, storage_path(pdf!(user)))

      refute has_element?(view, "#poppler-missing")
    end

    test "the warning is gone on the next visit once Poppler is installed", %{
      conn: conn,
      user: user
    } do
      dir = with_poppler(:missing)
      file = pdf!(user)
      {:ok, view, _html} = live(conn, storage_path(file))
      assert has_element?(view, "#poppler-missing")

      install_poppler(dir)
      {:ok, view, _html} = live(conn, storage_path(file))

      refute has_element?(view, "#poppler-missing")
    end

    test "an image shows no warning", %{conn: conn, user: user} do
      with_poppler(:missing)
      {:ok, view, _html} = live(conn, storage_path(image!(user)))

      refute has_element?(view, "#poppler-missing")
    end

    test "someone who cannot change the file is not shown the warning", %{
      conn: conn,
      user: user
    } do
      with_poppler(:missing)
      n = System.unique_integer([:positive])

      {:ok, library} =
        Libraries.create_system_library(
          %{"name" => "Managed #{n}", "slug" => "managed-#{n}"},
          hidden: true,
          media_listing: :admins,
          managed: true
        )

      file = pdf!(user, library_uuid: library.uuid)
      {:ok, view, _html} = live(conn, storage_path(file))

      # The managed library is the reason nobody changes the file from here.
      refute has_element?(view, "button[phx-click=regenerate_all]")
      refute has_element?(view, "#poppler-missing")
    end

    test "Regenerate on a PDF without Poppler says Poppler is the likely reason", %{
      conn: conn,
      user: user
    } do
      with_poppler(:missing)
      {:ok, view, _html} = live(conn, storage_path(pdf!(user)))

      view |> element("button[phx-click=regenerate_all]") |> render_click()
      render_async(view, 10_000)

      assert has_element?(view, "#flash-error", "Poppler")
      refute has_element?(view, "#flash-error", "could not be regenerated")
    end

    test "Regenerate on an image that fails keeps the generic message", %{
      conn: conn,
      user: user
    } do
      with_poppler(:missing)
      {:ok, view, _html} = live(conn, storage_path(image!(user)))

      view |> element("button[phx-click=regenerate_all]") |> render_click()
      render_async(view, 10_000)

      assert has_element?(view, "#flash-error", "could not be regenerated")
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
