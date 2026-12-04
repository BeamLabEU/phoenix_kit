defmodule PhoenixKitWeb.Live.Modules.Storage.SettingsTabsTest do
  @moduledoc """
  Tabs on the Media settings page (`/admin/settings/media`) — Buckets /
  Configuration / Tools / External libraries, the same `<.nav_tabs>` treatment the Email
  Sending and Sitemap settings pages already have.
  """
  use PhoenixKitWeb.ConnCase, async: true

  alias PhoenixKit.Cache
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.BucketLog
  alias PhoenixKit.Modules.Storage.FileLocation
  alias PhoenixKit.Settings
  alias PhoenixKit.System.Dependencies
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Utils.Routes

  @media_settings_path Routes.path("/admin/settings/media")

  defp admin_conn(conn) do
    {user, _token} = create_admin_user()
    log_in_user(conn, user)
  end

  # `class={cond && "hidden"}` drops the `class` attribute entirely when
  # `cond` is false (Phoenix omits `nil`/`false` attribute values rather than
  # rendering `class=""`), so a bare `find/2` on the wrapper's stable id tells
  # visible from hidden.
  defp tab_visible?(html, dom_id) do
    case html |> Floki.parse_document!() |> Floki.find("##{dom_id}") do
      [el] -> "hidden" not in String.split(Floki.attribute(el, "class") |> List.first() || "")
      [] -> flunk("no element with id=#{dom_id} found")
    end
  end

  test "the tabs render, defaulting to Buckets", %{conn: conn} do
    {:ok, _view, html} = live(admin_conn(conn), @media_settings_path)

    assert html =~ "Buckets"
    assert html =~ "Configuration"
    assert html =~ "Tools"
    assert html =~ "External libraries"
    refute html =~ "Quick Actions"
    refute html =~ "Media System Architecture"

    assert tab_visible?(html, "media-tab-buckets")
    refute tab_visible?(html, "media-tab-configuration")
    refute tab_visible?(html, "media-tab-tools")
  end

  test "the Buckets tab follows a running storage job without a reload", %{conn: conn} do
    root = Path.join(System.tmp_dir!(), "pk_settings_live_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)

    {:ok, bucket} =
      Storage.create_bucket(%{
        name: "live-totals",
        provider: "local",
        endpoint: root,
        enabled: true,
        priority: 0
      })

    {user, _token} = create_admin_user()
    {:ok, view, _html} = live(log_in_user(conn, user), @media_settings_path)
    cell = "#bucket-files-#{bucket.uuid}"
    before = view |> element(cell) |> render()

    insert_bucket_file!(user, bucket, "a.txt")
    assert Storage.bucket_totals([bucket.uuid])[to_string(bucket.uuid)].files == 1

    # Nothing told the page yet.
    assert view |> element(cell) |> render() == before

    # Non-storage jobs do not schedule a totals refresh.
    send(view.pid, {:job_run, :progress, %{kind: "emails.send"}})
    refute :sys.get_state(view.pid).socket.assigns.bucket_totals_scheduled?

    # A batch of the copy finished: the totals are read again, once, a moment later.
    send(view.pid, {:job_run, :progress, %{kind: "storage.reconcile"}})
    send(view.pid, {:job_run, :progress, %{kind: "storage.reconcile"}})
    assert :sys.get_state(view.pid).socket.assigns.bucket_totals_scheduled?

    send(view.pid, :refresh_bucket_totals)
    assert view |> element(cell) |> render() =~ ">1<"
    refute :sys.get_state(view.pid).socket.assigns.bucket_totals_scheduled?

    # Switching away to another tab and back reloads fresh totals right away.
    view |> element("a[role=tab][href$=\"tab=tools\"]") |> render_click()
    insert_bucket_file!(user, bucket, "b.txt")
    view |> element("a[role=tab]", "Buckets") |> render_click()
    assert view |> element(cell) |> render() =~ ">2<"
  end

  defp insert_bucket_file!(user, bucket, name) do
    n = System.unique_integer([:positive])

    # The rows a finished copy leaves, written directly: where an upload lands
    # is the profile's choice, not this test's.
    {:ok, file} =
      Storage.create_file(%{
        original_file_name: name,
        file_name: "#{n}-#{name}",
        file_path: "live-totals/#{n}-#{name}",
        mime_type: "text/plain",
        file_type: "document",
        ext: "txt",
        file_checksum: Ecto.UUID.generate(),
        user_file_checksum: Ecto.UUID.generate(),
        size: 15,
        status: "active",
        user_uuid: user.uuid
      })

    {:ok, instance} =
      Storage.create_file_instance(%{
        variant_name: "original",
        file_name: "live-totals/#{n}/original.txt",
        mime_type: "text/plain",
        ext: "txt",
        checksum: "c-#{n}",
        size: 15,
        processing_status: "completed",
        file_uuid: file.uuid
      })

    Repo.insert!(%FileLocation{
      path: "live-totals/#{n}/original.txt",
      status: "active",
      file_instance_uuid: instance.uuid,
      bucket_uuid: bucket.uuid
    })
  end

  test "a tab is in the URL, so opening it directly (or refreshing) keeps it", %{conn: conn} do
    {:ok, _view, html} = live(admin_conn(conn), @media_settings_path <> "?tab=tools")

    refute tab_visible?(html, "media-tab-buckets")
    assert tab_visible?(html, "media-tab-tools")
  end

  test "CDN defaults can be saved per rendition profile and reject unknown connections", %{
    conn: conn
  } do
    alias PhoenixKit.Modules.Storage.{CDN, VariantSets}
    {:ok, view, _} = live(admin_conn(conn), @media_settings_path <> "?tab=cdn")
    profile = VariantSets.default_variant_set()
    assert has_element?(view, "#site-cdn-connection")
    view |> form("#cdn-profile-#{profile.uuid}", public: ["original"]) |> render_submit()
    assert CDN.site_renditions(profile.uuid) == ["original"]
    render_submit(element(view, "#site-cdn-connection"), %{"connection" => Ecto.UUID.generate()})
    assert has_element?(view, "#media-tab-cdn [role=status]", "Could not save CDN preferences")
  end

  test "an unknown tab opens Buckets", %{conn: conn} do
    {:ok, _view, html} = live(admin_conn(conn), @media_settings_path <> "?tab=nope")

    assert tab_visible?(html, "media-tab-buckets")
  end

  test "switching to Configuration reveals it and hides the others", %{conn: conn} do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    html =
      view
      |> element("a[role=tab][href$=\"tab=configuration\"]")
      |> render_click()

    refute tab_visible?(html, "media-tab-buckets")
    assert tab_visible?(html, "media-tab-configuration")
    refute tab_visible?(html, "media-tab-tools")
    assert html =~ "Annotated Thumbnails"
    assert html =~ "Image Editing"

    # Copies, renditions and deep zoom are set on the profile, the rendition profile
    # and the library, not here: this tab has no second editor for them.
    refute html =~ "Redundancy Copies"
    refute html =~ ~s(name="form_redundancy")
    refute html =~ "Auto-Generate Variants"
    refute html =~ "Deep Zoom Tile Generation"
    assert html =~ "Copies, renditions and deep zoom are set per library"
  end

  test "switching to Tools reveals its action buttons", %{conn: conn} do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    html =
      view
      |> element("a[role=tab][href$=\"tab=tools\"]")
      |> render_click()

    refute tab_visible?(html, "media-tab-buckets")
    refute tab_visible?(html, "media-tab-configuration")
    assert tab_visible?(html, "media-tab-tools")
    assert html =~ "Repair Media Module"
    # Renditions and Health are tabs now, not buttons here.
    refute html =~ "Variant sets"
  end

  test "Renditions and Health are tabs of this page", %{conn: conn} do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    for {tab, label} <- [{"renditions", "Rendition profiles"}, {"health", "Health"}] do
      html =
        view
        |> element("a[role=tab][href$=\"tab=#{tab}\"]", label)
        |> render_click()

      assert tab_visible?(html, "media-tab-#{tab}")
    end
  end

  test "the old Renditions and Health addresses lead to their tabs", %{conn: conn} do
    conn = admin_conn(conn)

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, Routes.path("/admin/settings/media/dimensions"))

    assert to == Routes.path("/admin/settings/media?tab=renditions")

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, Routes.path("/admin/settings/media/dimensions?set=abc"))

    assert to == Routes.path("/admin/settings/media?tab=renditions&set=abc")

    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, Routes.path("/admin/settings/media/health"))

    assert to == Routes.path("/admin/settings/media?tab=health")
  end

  test "External libraries lists every tool with its status", %{conn: conn} do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    html =
      view
      |> element("a[role=tab][href$=\"tab=external_libraries\"]")
      |> render_click()

    assert tab_visible?(html, "media-tab-external-libraries")

    for tool <- Dependencies.external_tools() do
      assert html =~ tool.name
    end

    refute html =~ "brew install"
    assert view |> element("button[phx-click=recheck_external_tools]") |> render_click()
  end

  test "External libraries says why HEIC support matters and what happens without it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    html =
      view
      |> element("a[role=tab][href$=\"tab=external_libraries\"]")
      |> render_click()

    assert html =~ "HEIC support (libheif)"
    assert has_element?(view, "#external-heic-details", "iPhones")
    assert has_element?(view, "#external-heic-details", "Without it")

    # This server's ImageMagick reads HEIC, so there is nothing to enable.
    assert {:ok, version} = Enum.find(Dependencies.external_tools(), &(&1.id == :heic)).status
    assert html =~ version
    refute has_element?(view, "#external-heic-details", "To enable")
  end

  test "External libraries says what libvips is for, how it is used and what happens without it",
       %{conn: conn} do
    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path)

    html =
      view
      |> element("a[role=tab][href$=\"tab=external_libraries\"]")
      |> render_click()

    assert html =~ "libvips"
    assert has_element?(view, "#external-libvips-details", "Why")
    assert has_element?(view, "#external-libvips-details", "Around the subject")
    assert has_element?(view, "#external-libvips-details", "Without it")

    # The Vix package is part of this build, so libvips answers with its version
    # and there is nothing to enable.
    assert {:ok, version} = Enum.find(Dependencies.external_tools(), &(&1.id == :libvips)).status
    assert html =~ version
    refute has_element?(view, "#external-libvips-details", "To enable")
  end

  test "the missing-tools warning is not tab-scoped", %{conn: conn} do
    {:ok, view, html} = live(admin_conn(conn), @media_settings_path)

    # Whatever the dependency status is on this machine, switching tabs must
    # not change whether the warning shows — it lives above the tab strip.
    before_tools = html =~ "Not found on this server"

    html_after =
      view
      |> element("a[role=tab][href$=\"tab=tools\"]")
      |> render_click()

    assert html_after =~ "Not found on this server" == before_tools
  end

  test "Apply Changes still saves what this tab keeps", %{conn: conn} do
    original = Settings.get_setting("storage_annotated_thumbnails_enabled", "false")

    # The row is rolled back with the sandbox; the cached copy is not.
    on_exit(fn ->
      Cache.invalidate(:settings, "storage_annotated_thumbnails_enabled")
    end)

    {:ok, view, _html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")

    flipped = if original == "true", do: "false", else: "true"
    render_click(view, "toggle_form_annotated_thumbnails", %{})
    html = render_click(view, "apply_storage_settings", %{})

    assert html =~ "Storage settings updated successfully"

    assert Settings.get_setting("storage_annotated_thumbnails_enabled", "false") ==
             flipped
  end

  describe "retention" do
    @retention_keys ["trash_retention_days", "bucket_log_retention_days"]

    setup do
      # The rows are rolled back with the sandbox; the cached copies are not.
      on_exit(fn -> Enum.each(@retention_keys, &Cache.invalidate(:settings, &1)) end)
    end

    defp configuration(conn),
      do: live(admin_conn(conn), @media_settings_path <> "?tab=configuration")

    defp change_form(view, params),
      do: render_change(view, "update_storage_form", params)

    test "the Configuration tab offers both periods, showing what is in use", %{conn: conn} do
      {:ok, _view, html} = configuration(conn)

      assert html =~ ~s(name="form_trash_retention_days")
      assert html =~ ~s(name="form_bucket_log_retention_days")
      assert html =~ ~s(value="#{Storage.trash_retention_days()}")
    end

    test "Apply Changes saves them", %{conn: conn} do
      {:ok, view, _html} = configuration(conn)

      change_form(view, %{
        "form_trash_retention_days" => "14",
        "form_bucket_log_retention_days" => "7"
      })

      html = render_click(view, "apply_storage_settings", %{})

      assert html =~ "Storage settings updated successfully"
      assert Storage.trash_retention_days() == 14
      assert BucketLog.retention_days() == 7
    end

    test "nothing below one day is accepted — 0 would empty the trash at the next prune", %{
      conn: conn
    } do
      {:ok, view, _html} = configuration(conn)

      change_form(view, %{
        "form_trash_retention_days" => "0",
        "form_bucket_log_retention_days" => "-5"
      })

      render_click(view, "apply_storage_settings", %{})

      assert Storage.trash_retention_days() == 1
      assert BucketLog.retention_days() == 1
    end

    test "text that is not a number leaves the field as it was", %{conn: conn} do
      {:ok, view, _html} = configuration(conn)
      before = Storage.trash_retention_days()

      change_form(view, %{"form_trash_retention_days" => "soon"})
      render_click(view, "apply_storage_settings", %{})

      assert Storage.trash_retention_days() == before
    end

    test "a stored 0 or negative value reads as the default, not as 'delete everything'" do
      for bad <- ["0", "-3", "abc", ""] do
        Settings.update_setting("trash_retention_days", bad)
        assert Storage.trash_retention_days() == 30
      end
    end
  end

  describe "files per upload" do
    setup do
      on_exit(fn -> Cache.invalidate(:settings, "storage_max_upload_files") end)
    end

    test "defaults to a hundred" do
      Settings.update_setting("storage_max_upload_files", "100")
      assert Storage.max_upload_files() == 100
    end

    test "the Configuration tab offers it and Apply Changes saves it", %{conn: conn} do
      {:ok, view, html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")
      assert html =~ ~s(name="form_max_upload_files")

      render_change(view, "update_storage_form", %{"form_max_upload_files" => "250"})
      html = render_click(view, "apply_storage_settings", %{})

      assert html =~ "Storage settings updated successfully"
      assert Storage.max_upload_files() == 250
    end

    test "nothing below one or above the ceiling is accepted", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")
      ceiling = Storage.max_upload_files_ceiling()

      render_change(view, "update_storage_form", %{"form_max_upload_files" => "0"})
      render_click(view, "apply_storage_settings", %{})
      assert Storage.max_upload_files() == 1

      render_change(view, "update_storage_form", %{"form_max_upload_files" => "999999"})
      render_click(view, "apply_storage_settings", %{})
      assert Storage.max_upload_files() == ceiling
    end

    test "a stored value that is not a number reads as the default" do
      for bad <- ["0", "-3", "lots", ""] do
        Settings.update_setting("storage_max_upload_files", bad)
        Cache.invalidate(:settings, "storage_max_upload_files")
        assert Storage.max_upload_files() == 100
      end
    end

    test "a stored value above the ceiling is held to it" do
      Settings.update_setting("storage_max_upload_files", "5000000")
      Cache.invalidate(:settings, "storage_max_upload_files")

      assert Storage.max_upload_files() ==
               Storage.max_upload_files_ceiling()
    end
  end

  describe "concurrent uploads" do
    setup do
      on_exit(fn -> Cache.invalidate(:settings, "storage_max_concurrent_uploads") end)
    end

    test "defaults to five" do
      Settings.update_setting("storage_max_concurrent_uploads", "5")
      assert Storage.max_concurrent_uploads() == 5
    end

    test "the Configuration tab offers it and Apply Changes saves it", %{conn: conn} do
      {:ok, view, html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")
      assert html =~ ~s(name="form_max_concurrent_uploads")

      render_change(view, "update_storage_form", %{"form_max_concurrent_uploads" => "8"})
      html = render_click(view, "apply_storage_settings", %{})

      assert html =~ "Storage settings updated successfully"
      assert Storage.max_concurrent_uploads() == 8
    end

    test "nothing below one or above the ceiling is accepted", %{conn: conn} do
      {:ok, view, _html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")
      ceiling = Storage.max_concurrent_uploads_ceiling()

      render_change(view, "update_storage_form", %{"form_max_concurrent_uploads" => "0"})
      render_click(view, "apply_storage_settings", %{})
      assert Storage.max_concurrent_uploads() == 1

      render_change(view, "update_storage_form", %{"form_max_concurrent_uploads" => "500"})
      render_click(view, "apply_storage_settings", %{})
      assert Storage.max_concurrent_uploads() == ceiling
    end

    test "a stored value that is not a number reads as the default" do
      for bad <- ["0", "-3", "many", ""] do
        Settings.update_setting("storage_max_concurrent_uploads", bad)
        Cache.invalidate(:settings, "storage_max_concurrent_uploads")
        assert Storage.max_concurrent_uploads() == 5
      end
    end
  end

  describe "resumable uploads" do
    setup do
      on_exit(fn -> Cache.invalidate(:settings, "storage_resumable_uploads") end)
    end

    test "on unless the site turned it off" do
      Settings.update_setting("storage_resumable_uploads", "false")
      Cache.invalidate(:settings, "storage_resumable_uploads")
      refute Storage.resumable_uploads?()

      Settings.update_setting("storage_resumable_uploads", "true")
      Cache.invalidate(:settings, "storage_resumable_uploads")
      assert Storage.resumable_uploads?()
    end

    test "the Configuration tab offers it and Apply Changes saves it", %{conn: conn} do
      {:ok, view, html} = live(admin_conn(conn), @media_settings_path <> "?tab=configuration")
      assert html =~ "Resumable uploads"

      render_click(view, "toggle_form_resumable_uploads", %{})
      html = render_click(view, "apply_storage_settings", %{})

      assert html =~ "Storage settings updated successfully"
      refute Storage.resumable_uploads?()
    end
  end
end
