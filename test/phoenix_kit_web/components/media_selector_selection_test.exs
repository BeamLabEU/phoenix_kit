defmodule PhoenixKitWeb.Live.Components.MediaSelectorSelectionTest do
  @moduledoc """
  The media selector hands its host whatever was picked, and hosts point
  records at it (an avatar, a featured image). A file uuid the browser
  sends is taken only when the picker could have listed that file: inside
  its scope folder, of its locked type, live.
  """

  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Live.Components.MediaSelectorModal

  defmodule Host do
    @moduledoc false
    use Phoenix.LiveView

    def mount(_params, session, socket) do
      {:ok,
       assign(socket,
         test_pid: session["test_pid"],
         scope: session["scope"],
         mode: String.to_existing_atom(session["mode"] || "single"),
         lock: session["lock"] || false,
         filter: String.to_existing_atom(session["filter"] || "image"),
         show: Map.get(session, "show", true),
         user: session["user"] && Auth.get_user(session["user"]),
         browse: Map.get(session, "browse", true)
       )}
    end

    def render(assigns) do
      ~H"""
      <.live_component
        module={MediaSelectorModal}
        id="picker"
        show={@show}
        mode={@mode}
        selected_uuids={[]}
        scope_folder_id={@scope}
        file_type_filter={@filter}
        lock_file_type={@lock}
        browse={@browse}
        phoenix_kit_current_user={@user}
      />
      """
    end

    def handle_info({:media_selected, uuids}, socket) do
      send(socket.assigns.test_pid, {:picked, uuids})
      {:noreply, socket}
    end

    # What a host does to open or close the picker, or to open it for another
    # field.
    def handle_info({:set, changes}, socket), do: {:noreply, assign(socket, changes)}

    def handle_info(_message, socket), do: {:noreply, socket}
  end

  defp file!(folder, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct(
        %StorageFile{
          original_file_name: "f#{n}.png",
          file_name: "f#{n}.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: "ms-#{n}",
          user_file_checksum: "ms-u-#{n}",
          size: 1,
          status: "active",
          folder_uuid: folder && folder.uuid,
          user_uuid: Process.get(:owner_uuid)
        },
        attrs
      )
    )
  end

  defp open(conn, scope, opts \\ []) do
    live_isolated(conn, Host,
      session: %{
        "test_pid" => self(),
        "scope" => scope && scope.uuid,
        "mode" => to_string(Keyword.get(opts, :mode, :single)),
        "lock" => Keyword.get(opts, :lock, false),
        "filter" => to_string(Keyword.get(opts, :filter, :image)),
        "show" => Keyword.get(opts, :show, true),
        "user" => opts[:user],
        "browse" => Keyword.get(opts, :browse, true)
      }
    )
  end

  # A forged pick: a listed tile's event carrying another file's uuid — what
  # a crafted websocket frame does — then Confirm, if anything got selected.
  defp forge(view, listed, uuid) do
    view
    |> element(~s(div[phx-value-file-uuid="#{listed.uuid}"]))
    |> render_click(%{"file-uuid" => uuid})

    unless has_element?(view, ~s(button[phx-click="confirm_selection"][disabled])),
      do: confirm(view)
  end

  defp forge_double_click(view, uuid) do
    view
    |> with_target("#media-selector-modal-backdrop-picker")
    |> render_hook("quick_confirm", %{"file-uuid" => uuid})
  end

  defp confirm(view),
    do: view |> element(~s(button[phx-click="confirm_selection"])) |> render_click()

  setup do
    {user, _token} = create_admin_user()
    Process.put(:owner_uuid, user.uuid)
    {:ok, scope} = Storage.create_folder(%{name: "Scope #{System.unique_integer([:positive])}"})
    {:ok, other} = Storage.create_folder(%{name: "Other #{System.unique_integer([:positive])}"})
    %{scope: scope, other: other}
  end

  # The browser client refuses a change event from a field outside a form;
  # LiveViewTest does not, so the markup is what has to be asserted.
  test "every field with phx-change sits in a form", %{conn: conn, scope: scope} do
    {:ok, view, _html} = open(conn, scope)

    doc = view |> render() |> LazyHTML.from_fragment()
    fields = LazyHTML.query(doc, ":is(input, select, textarea)[phx-change]")
    in_forms = LazyHTML.query(doc, "form :is(input, select, textarea)[phx-change]")

    assert LazyHTML.attribute(in_forms, "name") == LazyHTML.attribute(fields, "name")
    assert has_element?(view, "form#picker-type-filter select[name=filter]")
  end

  # With storage configured the picker allows uploads, and the `accept` list
  # follows the type filter: `allow_upload/3` raises on an extension it has no
  # MIME type for.
  describe "the upload's accept list, with storage configured" do
    setup do
      # LiveView's own uploader, so the preflight runs over its channel.
      {:ok, _} = PhoenixKit.Settings.update_setting("storage_resumable_uploads", "false")

      {:ok, _bucket} =
        Storage.create_bucket(%{
          name: "selector-accept-#{System.unique_integer([:positive])}",
          provider: "local",
          endpoint: Path.join(System.tmp_dir!(), "pk_selector_accept"),
          enabled: true,
          priority: 0
        })

      :ok
    end

    defp accept(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#picker-upload-form input[type=file]")
      |> LazyHTML.attribute("accept")
      |> Enum.flat_map(&String.split(&1, ","))
    end

    defp choose(view, filter),
      do:
        view |> element("form#picker-type-filter select") |> render_change(%{"filter" => filter})

    defp input(view, name, type, content) do
      file_input(view, "#picker-upload-form", :media_files, [
        %{name: name, content: content, type: type}
      ])
    end

    # What the upload manager adds. The test client has no option for it, so it
    # is put on the entries the preflight sends.
    defp tag(input, nil), do: input

    defp tag(input, type) do
      meta = %{"pk_type" => type}
      %{input | entries: Enum.map(input.entries, &Map.put(&1, "meta", meta))}
    end

    # The preflight is where the server checks a file. The upload starts by
    # itself, so a refusal comes back inside an `:ok` reply.
    defp offer(view, name, type, picked_under \\ nil) do
      {:ok, reply} = view |> input(name, type, "x") |> tag(picked_under) |> preflight_upload()

      reply.errors |> Map.values() |> List.flatten()
    end

    test "every value of the type filter can be chosen", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, filter: :all)

      choose(view, "image")
      assert ".png" in accept(view)

      choose(view, "video")
      assert ".mp4" in accept(view)
      assert "video/*" in accept(view)

      choose(view, "audio")
      assert ".mp3" in accept(view)
      assert "audio/*" in accept(view)

      choose(view, "all")
      assert accept(view) == []
    end

    test "a picker locked to video or audio opens", %{conn: conn, scope: scope} do
      for filter <- [:video, :audio] do
        {:ok, view, _html} = open(conn, scope, filter: filter, lock: true)
        assert "#{filter}/*" in accept(view)
      end
    end

    test "a type the list cannot name by extension is still taken", %{conn: conn, scope: scope} do
      {:ok, video, _html} = open(conn, scope, filter: :video, lock: true)
      assert offer(video, "clip.mkv", "video/x-matroska") == []

      {:ok, audio, _html} = open(conn, scope, filter: :audio, lock: true)
      assert offer(audio, "song.flac", "audio/flac") == []
    end

    # A browser calls these images too; the dialog does not offer them.
    test "an image picker refuses TIFF and PSD", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, lock: true)

      assert offer(view, "scan.tiff", "image/tiff") == [:not_accepted]
      assert offer(view, "art.psd", "image/vnd.adobe.photoshop") == [:not_accepted]
    end

    test "an offered image is taken by its extension or by its type",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, lock: true)

      assert offer(view, "photo.jfif", "image/jpeg") == []
      assert offer(view, "photo", "image/webp") == []
      assert offer(view, "PHOTO.HEIC", "") == []
      assert offer(view, "logo.svg", "image/svg+xml") == []
    end

    test "a file of another family is refused", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, filter: :video, lock: true)

      assert offer(view, "photo.png", "image/png") == [:not_accepted]
    end

    test "a reopened picker takes its own filter's files again", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope)

      choose(view, "video")
      set(view, show: false)
      set(view, show: true)

      assert offer(view, "photo.png", "image/png") == []
      assert offer(view, "clip.mp4", "video/mp4") == [:not_accepted]
    end

    test "a picker opened for another type takes that type", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, show: false)

      set(view, filter: :audio, lock: true, show: true)

      assert offer(view, "song.mp3", "audio/mpeg") == []
      assert offer(view, "photo.png", "image/png") == [:not_accepted]
    end

    test "a refusal does not outlive the filter that made it", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, filter: :video)
      assert offer(view, "photo.png", "image/png") == [:not_accepted]

      choose(view, "all")

      assert accept(view) == []
      assert offer(view, "photo.png", "image/png") == []
    end

    test "the file input carries the type in force", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope)
      tagged = &has_element?(view, ~s(#picker-upload-form input[data-pk-upload-tag="#{&1}"]))

      assert tagged.("image")
      choose(view, "video")
      assert tagged.("video")
    end

    # The upload manager hands a queued file over after the filter has changed.
    test "a queued file is taken if it fits the type chosen now or when it was picked",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope)
      choose(view, "video")

      for name <- ~w(one.png two.png three.png) do
        assert offer(view, name, "image/png", "image") == []
      end

      assert offer(view, "clip.mp4", "video/mp4", "image") == []
      assert offer(view, "photo.png", "image/png") == [:not_accepted]
      assert offer(view, "song.mp3", "audio/mpeg", "image") == [:not_accepted]
    end

    test "a locked type holds whatever a file is tagged with", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, filter: :audio, lock: true)

      assert offer(view, "photo.png", "image/png", "image") == [:not_accepted]
      assert offer(view, "photo2.png", "image/png", "all") == [:not_accepted]
    end

    test "a refused file leaves the upload when the type changes", %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope, filter: :video)
      assert offer(view, "photo.png", "image/png") == [:not_accepted]
      assert render(view) =~ "data-pk-upload-entry"

      choose(view, "all")

      refute render(view) =~ "data-pk-upload-entry"
    end

    test "cancelling a file that is already gone leaves the page running",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = open(conn, scope)

      view
      |> with_target("#media-selector-modal-backdrop-picker")
      |> render_hook("cancel_upload", %{"ref" => "gone"})

      assert Process.alive?(view.pid)
      assert offer(view, "photo.png", "image/png") == []
    end

    test "a LiveView without the validator option is not handed it" do
      older = %{__struct__: Phoenix.LiveView.UploadConfig}

      refute MediaSelectorModal.upload_validator_supported?(older)
      assert MediaSelectorModal.upload_validator_supported?()
      refute Keyword.has_key?(MediaSelectorModal.upload_options(:rule, false), :validator)
      assert is_function(MediaSelectorModal.upload_options(:rule, true)[:validator], 1)
    end

    defp store_jobs! do
      start_supervised!(
        {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
      )
    end

    test "a filter chosen while a file is on its way does not cut it off", %{
      conn: conn,
      scope: scope
    } do
      store_jobs!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))
      input = input(view, "slow.png", "image/png", "fake png bytes")

      render_upload(input, "slow.png", 50)
      choose(view, "video")
      assert "video/*" in accept(view)

      render_upload(input, "slow.png", 50)

      assert Repo.get_by(StorageFile, original_file_name: "slow.png")
      refute render(view) =~ "data-pk-upload-entry"
    end

    test "a type the caller locks while a file is on its way stops it", %{
      conn: conn,
      scope: scope
    } do
      store_jobs!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))
      input = input(view, "late.png", "image/png", "fake png bytes")

      render_upload(input, "late.png", 30)
      set(view, filter: :video, lock: true)
      render_upload(input, "late.png", 30)

      # The upload panel is told: a file which only vanishes reads as saved.
      refused = "[data-pk-upload-entry][data-error=not_accepted]"
      assert has_element?(view, refused)
      refute Repo.get_by(StorageFile, original_file_name: "late.png")

      [ref] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(refused)
        |> LazyHTML.attribute("data-ref")

      view
      |> with_target("#media-selector-modal-backdrop-picker")
      |> render_hook("cancel_upload", %{"ref" => ref})

      assert eventually(fn -> not (render(view) =~ "data-pk-upload-entry") end)
    end

    test "the refusal goes with the type it was made under", %{conn: conn, scope: scope} do
      store_jobs!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))
      input = input(view, "late.png", "image/png", "fake png bytes")

      render_upload(input, "late.png", 30)
      set(view, filter: :video, lock: true)
      render_upload(input, "late.png", 30)
      assert has_element?(view, "[data-pk-upload-entry][data-error=not_accepted]")

      set(view, filter: :image)

      assert eventually(fn -> not (render(view) =~ "data-pk-upload-entry") end)
    end

    test "a file that could not be stored is listed as failed and can be sent again",
         %{conn: conn, scope: scope} do
      store_jobs!()
      break_storage!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))
      failed = "[data-pk-upload-entry][data-error=not_saved]"

      view |> input("kept.png", "image/png", "kept bytes") |> render_upload("kept.png")

      assert has_element?(view, failed)
      refute Repo.get_by(StorageFile, original_file_name: "kept.png")

      point_buckets_at(Path.join(System.tmp_dir!(), "pk_selector_accept"))
      [ref] = view |> render() |> refs(failed)

      view
      |> with_target("#media-selector-modal-backdrop-picker")
      |> render_hook("cancel_upload", %{"ref" => ref})

      view |> input("kept.png", "image/png", "kept bytes") |> render_upload("kept.png")

      refute has_element?(view, failed)
      assert Repo.get_by(StorageFile, original_file_name: "kept.png")
    end

    defp refs(html, selector) do
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(selector)
      |> LazyHTML.attribute("data-ref")
    end

    # A plain file where the local bucket expects its folder: every write fails.
    defp break_storage! do
      path = Path.join(System.tmp_dir!(), "pk_blocked_#{System.unique_integer([:positive])}")
      File.write!(path, "")
      on_exit(fn -> File.rm(path) end)
      point_buckets_at(path)
    end

    defp point_buckets_at(path) do
      for bucket <- Storage.list_buckets() do
        {:ok, _} = Storage.update_bucket(bucket, %{endpoint: path})
      end

      :persistent_term.erase(:phoenix_kit_buckets_cache)
    end

    # What the browser's uploader is told when it offers this file: where the
    # server assembles it and how much of it is there already.
    defp resumable_meta(name, content) do
      entry = %{client_name: name, client_size: byte_size(content), client_last_modified: 1}
      user = Auth.get_user(Process.get(:owner_uuid))

      socket = %Phoenix.LiveView.Socket{
        endpoint: PhoenixKitWeb.Endpoint,
        assigns: %{__changed__: %{}, phoenix_kit_current_user: user}
      }

      {:ok, meta, _} = PhoenixKitWeb.ResumableUpload.external().(entry, socket)
      meta
    end

    test "a file that could not be stored keeps its received bytes",
         %{conn: conn, scope: scope} do
      {:ok, _} = PhoenixKit.Settings.update_setting("storage_resumable_uploads", "true")
      parts = Path.join(System.tmp_dir!(), "pk_parts_#{System.unique_integer([:positive])}")
      Application.put_env(:phoenix_kit, :resumable_upload_dir, parts)

      on_exit(fn ->
        Application.delete_env(:phoenix_kit, :resumable_upload_dir)
        File.rm_rf(parts)
      end)

      store_jobs!()
      break_storage!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))

      content = "resumable bytes #{System.unique_integer()}"
      %{path: path} = resumable_meta("big.png", content)
      File.mkdir_p!(Path.dirname(path))
      # The JavaScript uploader does not run here: the bytes arrive by hand.
      File.write!(path, content)

      send_file = fn ->
        view
        |> file_input("#picker-upload-form", :media_files, [
          %{name: "big.png", content: content, type: "image/png", last_modified: 1}
        ])
        |> render_upload("big.png")
      end

      send_file.()

      refute Repo.get_by(StorageFile, original_file_name: "big.png")
      assert File.read!(path) == content
      assert has_element?(view, "[data-pk-upload-entry][data-error=not_saved]")

      point_buckets_at(Path.join(System.tmp_dir!(), "pk_selector_accept"))
      # Sent again: the server answers that it holds every byte already.
      assert resumable_meta("big.png", content).offset == byte_size(content)

      send_file.()

      assert Repo.get_by(StorageFile, original_file_name: "big.png")
      refute File.exists?(path)
    end

    test "the same file sent twice at once is saved once, with no failure told",
         %{conn: conn, scope: scope} do
      {:ok, _} = PhoenixKit.Settings.update_setting("storage_resumable_uploads", "true")
      parts = Path.join(System.tmp_dir!(), "pk_parts_#{System.unique_integer([:positive])}")
      Application.put_env(:phoenix_kit, :resumable_upload_dir, parts)

      on_exit(fn ->
        Application.delete_env(:phoenix_kit, :resumable_upload_dir)
        File.rm_rf(parts)
      end)

      store_jobs!()
      {:ok, view, _html} = open(conn, scope, user: Process.get(:owner_uuid))

      # An even length: the test client sends it in two exact halves.
      content = String.pad_trailing("resumable bytes #{System.unique_integer()}", 100, "x")
      %{path: path} = resumable_meta("twice.png", content)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)

      pick = fn ->
        file_input(view, "#picker-upload-form", :media_files, [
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

    # A dropped channel reports to the LiveView after the call that dropped it.
    defp eventually(check, attempts \\ 100) do
      cond do
        check.() -> true
        attempts == 0 -> false
        true -> Process.sleep(20) && eventually(check, attempts - 1)
      end
    end

    defp set(view, changes) do
      send(view.pid, {:set, changes})
      render(view)
    end
  end

  test "a file the picker lists is picked", %{conn: conn, scope: scope} do
    inside = file!(scope)
    {:ok, view, _html} = open(conn, scope)

    view |> element(~s(div[phx-value-file-uuid="#{inside.uuid}"])) |> render_click()
    confirm(view)
    assert_receive {:picked, [picked]}
    assert picked == inside.uuid
  end

  test "a forged uuid outside the scope folder is refused", %{
    conn: conn,
    scope: scope,
    other: other
  } do
    inside = file!(scope)
    outside = file!(other)
    {:ok, view, _html} = open(conn, scope)

    forge(view, inside, outside.uuid)
    refute_receive {:picked, _}, 100
  end

  test "a forged double-click on a file outside the scope is refused", %{
    conn: conn,
    scope: scope,
    other: other
  } do
    inside = file!(scope)
    outside = file!(other)
    {:ok, view, _html} = open(conn, scope)

    forge_double_click(view, outside.uuid)
    refute_receive {:picked, _}, 100

    forge_double_click(view, inside.uuid)
    assert_receive {:picked, [picked]}
    assert picked == inside.uuid
  end

  test "a trashed file, or one of another type when the type is locked, is refused", %{
    conn: conn,
    scope: scope
  } do
    inside = file!(scope)
    trashed = file!(scope, %{status: "trashed"})
    video = file!(scope, %{file_type: "video", mime_type: "video/mp4"})
    {:ok, view, _html} = open(conn, scope, lock: true)

    forge(view, inside, trashed.uuid)
    refute_receive {:picked, _}, 100
    forge(view, inside, video.uuid)
    refute_receive {:picked, _}, 100
  end

  test "an upload-only picker lists nothing, so it picks nothing it was sent", %{
    conn: conn,
    scope: scope
  } do
    inside = file!(scope)
    {:ok, view, _html} = open(conn, scope, browse: false)

    view
    |> with_target("#media-selector-modal-backdrop-picker")
    |> render_hook("toggle_selection", %{"file-uuid" => inside.uuid})

    # Nothing was selected, so there is nothing to confirm.
    assert has_element?(view, ~s(button[phx-click="confirm_selection"][disabled]))

    forge_double_click(view, inside.uuid)
    refute_receive {:picked, _}, 100
  end
end
