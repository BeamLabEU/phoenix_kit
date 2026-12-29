defmodule PhoenixKitWeb.Live.Users.MediaSelectorSaveFailureTest do
  @moduledoc """
  The media selector page when a file arrives in full but cannot be stored:
  the upload panel lists it as failed, and it can be sent again.

  Not async: it points the storage buckets at a path every write fails on,
  and the bucket cache is one for the whole run.
  """

  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/media/selector")
  @failed "[data-pk-upload-entry][data-error=not_saved]"

  setup %{conn: conn} do
    # LiveView's own uploader: `render_upload` sends the bytes over its channel.
    {:ok, _} = PhoenixKit.Settings.update_setting("storage_resumable_uploads", "false")

    unique = System.unique_integer([:positive])
    root = Path.join(System.tmp_dir!(), "pk_selector_page_#{unique}")
    # A plain file where the bucket expects its folder: every write fails.
    File.write!(root <> ".blocked", "")

    {:ok, _bucket} =
      Storage.create_bucket(%{
        name: "selector-page-save-failure-#{unique}",
        provider: "local",
        endpoint: root,
        enabled: true,
        priority: 0
      })

    point_buckets_at(root <> ".blocked")

    start_supervised!(
      {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
    )

    on_exit(fn ->
      File.rm_rf(root)
      File.rm(root <> ".blocked")
      :persistent_term.erase(:phoenix_kit_buckets_cache)
    end)

    {user, _token} = create_admin_user()
    {:ok, view, _html} = conn |> log_in_user(user) |> live("#{@path}?return_to=%2Fadmin")

    %{view: view, root: root, user: user}
  end

  defp point_buckets_at(path) do
    for bucket <- Storage.list_buckets() do
      {:ok, _} = Storage.update_bucket(bucket, %{endpoint: path})
    end

    :persistent_term.erase(:phoenix_kit_buckets_cache)
  end

  defp send_file(view, name) do
    view
    |> file_input("#media-selector-upload-form", :media_files, [
      %{name: name, content: "kept bytes", type: "image/png"}
    ])
    |> render_upload(name)
  end

  defp refs(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("data-ref")
  end

  test "is listed as failed, not as uploaded, and can be sent again", %{view: view, root: root} do
    send_file(view, "kept.png")

    assert has_element?(view, @failed)
    # One row for the file: the entry that carried it has left the upload.
    assert [ref] = refs(view, "[data-pk-upload-entry]")
    assert has_element?(view, "#media-selector-upload-manager[data-cancel-event=cancel_upload]")
    refute Repo.get_by(StorageFile, original_file_name: "kept.png")

    point_buckets_at(root)
    render_hook(view, "cancel_upload", %{"ref" => ref})
    refute has_element?(view, "[data-pk-upload-entry]")

    send_file(view, "kept.png")

    refute has_element?(view, @failed)
    assert Repo.get_by(StorageFile, original_file_name: "kept.png")
  end

  test "sent again without a cancel, the old failure is over", %{view: view, root: root} do
    send_file(view, "kept.png")
    assert has_element?(view, @failed)

    point_buckets_at(root)

    again =
      file_input(view, "#media-selector-upload-form", :media_files, [
        %{name: "kept.png", content: "kept bytes", type: "image/png"}
      ])

    # What the browser does: the server hears of the file, then the form
    # changes while its bytes are on their way.
    render_upload(again, "kept.png", 50)
    view |> element("#media-selector-upload-form") |> render_change()
    refute has_element?(view, @failed)
    render_upload(again, "kept.png", 50)

    refute has_element?(view, @failed)
    assert Repo.get_by(StorageFile, original_file_name: "kept.png")
  end

  test "a write that fails is not reported as a missing bucket", %{view: view} do
    send_file(view, "kept.png")

    html = render(view)
    assert html =~ "The server could not save it."
    refute html =~ "storage bucket"
  end

  test "the failed row carries the reason", %{view: view} do
    send_file(view, "kept.png")

    assert has_element?(view, @failed <> ~s([data-error-message="The server could not save it."]))
  end

  test "with no bucket to write to, that is the reason given", %{view: view} do
    # A bucket in use cannot be disabled through the API, so switch them off
    # underneath it.
    Repo.update_all(Storage.Bucket, set: [enabled: false])
    :persistent_term.erase(:phoenix_kit_buckets_cache)

    send_file(view, "kept.png")

    assert render(view) =~ "No storage is set up to receive files."
  end

  # A resumable upload is named after the file, so both entries share one
  # assembled file and the first to finish takes it.
  test "the same file sent twice at once is saved once, with no failure told",
       %{conn: conn, root: root, user: user} do
    point_buckets_at(root)
    {:ok, _} = PhoenixKit.Settings.update_setting("storage_resumable_uploads", "true")
    parts = Path.join(System.tmp_dir!(), "pk_parts_#{System.unique_integer([:positive])}")
    Application.put_env(:phoenix_kit, :resumable_upload_dir, parts)

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, :resumable_upload_dir)
      File.rm_rf(parts)
    end)

    {:ok, view, _html} = conn |> log_in_user(user) |> live("#{@path}?return_to=%2Fadmin")
    # An even length: the test client sends it in two exact halves.
    content = String.pad_trailing("resumable bytes #{System.unique_integer()}", 100, "x")
    put_parts!(user, "twice.png", content)

    pick = fn ->
      file_input(view, "#media-selector-upload-form", :media_files, [
        %{name: "twice.png", content: content, type: "image/png", last_modified: 1}
      ])
    end

    first = pick.()
    render_upload(first, "twice.png", 50)
    second = pick.()
    render_upload(second, "twice.png", 50)
    render_upload(first, "twice.png", 50)
    render_upload(second, "twice.png", 50)

    refute has_element?(view, "[data-pk-upload-entry]")
    refute render(view) =~ "The server could not save it."
    assert [_one] = Repo.all_by(StorageFile, original_file_name: "twice.png")
  end

  # The JavaScript uploader does not run here: the bytes arrive by hand.
  defp put_parts!(user, name, content) do
    entry = %{client_name: name, client_size: byte_size(content), client_last_modified: 1}

    socket = %Phoenix.LiveView.Socket{
      endpoint: PhoenixKitWeb.Endpoint,
      assigns: %{__changed__: %{}, phoenix_kit_current_user: user}
    }

    {:ok, %{path: path}, _} = PhoenixKitWeb.ResumableUpload.external().(entry, socket)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  test "a cancel for an entry that is gone does nothing", %{view: view} do
    render_hook(view, "cancel_upload", %{"ref" => "99"})

    refute has_element?(view, "[data-pk-upload-entry]")
  end
end
