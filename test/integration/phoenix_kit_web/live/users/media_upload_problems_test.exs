defmodule PhoenixKitWeb.Live.Users.MediaUploadProblemsTest do
  @moduledoc """
  Reported from the field: a client uploaded about ten pictures, six
  arrived, and nothing said which four were missing or offered a way to try
  again. Every way an upload can fail to land is now a named row in the
  media browser's "Upload problems" panel:

    * turned away before transfer — more than fit at once, too large — with
      the entry cleared so it stops holding a slot;
    * received but not stored — kept in the user's UploadInbox with why,
      retryable, and still listed after a reload;
    * received but never finished (the LiveView died, the page reloaded) —
      listed as interrupted, retryable;
    * a store that raises — one failed upload, not a dead LiveView.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Library, UploadInbox}
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @buckets_cache :phoenix_kit_buckets_cache

  setup do
    # These tests drive LiveView's own uploader (`render_upload` sends the
    # bytes over the upload channel); the resumable path has its own test.
    {:ok, _} = Settings.update_setting("storage_resumable_uploads", "false")
    :persistent_term.erase(@buckets_cache)
    n = System.unique_integer([:positive])
    root = Path.join(System.tmp_dir!(), "pk_upload_problems_#{n}")
    inbox = Path.join(System.tmp_dir!(), "pk_upload_problems_inbox_#{n}")
    previous_inbox = Application.get_env(:phoenix_kit, :upload_inbox_dir)
    Application.put_env(:phoenix_kit, :upload_inbox_dir, inbox)

    {:ok, _bucket} =
      Storage.create_bucket(%{
        name: "upload-problems-#{n}",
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

      if previous_inbox,
        do: Application.put_env(:phoenix_kit, :upload_inbox_dir, previous_inbox),
        else: Application.delete_env(:phoenix_kit, :upload_inbox_dir)

      File.rm_rf(root)
      File.rm_rf(inbox)
    end)

    {user, _token} = create_admin_user()
    %{user: user}
  end

  defp open(conn, user) do
    {:ok, view, _html} = live(log_in_user(conn, user), Routes.path("/admin/media"))
    view
  end

  defp files(names),
    do:
      Enum.map(
        names,
        &%{name: &1, content: "#{&1}-#{System.unique_integer()}", type: "image/png"}
      )

  defp drop(view, files) do
    file_input(view, "#folder-drop-upload-form", :media_files, files)
  end

  # The browser stores, then waits out its batch window before settling.
  defp settle(view) do
    Process.sleep(800)
    render(view)
  end

  defp stored_count(user) do
    Repo.aggregate(from(f in Storage.File, where: f.user_uuid == ^user.uuid), :count)
  end

  defp entries(view), do: :sys.get_state(view.pid).socket.assigns.uploads.media_files.entries

  # A bucket in use cannot be disabled through the API (rightly), so the test
  # switches every bucket off underneath it — inside the sandbox transaction,
  # rolled back with the test. The store then answers :no_buckets_configured,
  # a real failure through the real path.
  defp storage_off do
    Repo.update_all(Storage.Bucket, set: [enabled: false])
    :persistent_term.erase(@buckets_cache)
  end

  defp storage_on do
    Repo.update_all(Storage.Bucket, set: [enabled: true])
    :persistent_term.erase(@buckets_cache)
  end

  describe "turned away before transfer" do
    test "more than the limit at once: the limit uploads, the next is named — and stops holding a slot",
         %{conn: conn, user: user} do
      {:ok, _} = Settings.update_setting("storage_max_upload_files", "10")
      on_exit(fn -> PhoenixKit.Cache.invalidate(:settings, "storage_max_upload_files") end)

      view = open(conn, user)
      dropped = files(for i <- 1..11, do: "pic#{i}.png")
      input = drop(view, dropped)

      for i <- 1..10, do: render_upload(input, "pic#{i}.png")
      html = settle(view)

      assert stored_count(user) == 10
      assert html =~ "1 file did not upload"
      assert html =~ "pic11.png"
      assert html =~ "Up to 10 files upload at once"

      assert entries(view) == [],
             "a rejected entry left in the list sits at 0% forever and costs the next drop a slot"
    end

    test "the limit is the site's setting, not a fixed ten", %{conn: conn, user: user} do
      {:ok, _} = Settings.update_setting("storage_max_upload_files", "3")
      on_exit(fn -> PhoenixKit.Cache.invalidate(:settings, "storage_max_upload_files") end)

      view = open(conn, user)
      input = drop(view, files(for i <- 1..4, do: "p#{i}.png"))

      for i <- 1..3, do: render_upload(input, "p#{i}.png")
      html = settle(view)

      assert stored_count(user) == 3
      assert html =~ "Up to 3 files upload at once"
    end

    test "by default a hundred can go at once — twelve is no trouble", %{conn: conn, user: user} do
      view = open(conn, user)
      dropped = files(for i <- 1..12, do: "many#{i}.png")
      input = drop(view, dropped)

      for i <- 1..12, do: render_upload(input, "many#{i}.png")
      html = settle(view)

      assert stored_count(user) == 12
      refute html =~ "did not upload"
    end

    test "the browser carries the upload manager, capped by the site's setting", %{
      conn: conn,
      user: user
    } do
      view = open(conn, user)
      html = render(view)

      assert html =~ ~s(phx-hook="UploadManager")
      assert html =~ ~s(data-max="5")
      # One input for the upload, as before: the manager takes what arrives
      # there rather than adding a second.
      assert length(Regex.scan(~r/data-phx-upload-ref=/, html)) == 1

      {:ok, _} = Settings.update_setting("storage_max_concurrent_uploads", "2")
      on_exit(fn -> PhoenixKit.Cache.invalidate(:settings, "storage_max_concurrent_uploads") end)

      assert render(open(conn, user)) =~ ~s(data-max="2")
    end

    test "the manager's cancel button cancels the entry", %{conn: conn, user: user} do
      view = open(conn, user)
      input = drop(view, files(["slow.png"]))
      render_upload(input, "slow.png", 10)
      [entry] = entries(view)

      render_hook(view, "pk_upload_cancel", %{"ref" => entry.ref, "name" => "media_files"})

      assert entries(view) == []
    end

    test "the upload area says how many files fit", %{conn: conn, user: user} do
      view = open(conn, user)

      html =
        view
        |> element(~s(button.btn-primary[phx-click="toggle_upload"]))
        |> render_click()

      assert html =~ "up to 100 files at once"
    end

    test "a file over the size limit is named with the limit", %{conn: conn, user: user} do
      {:ok, _} = Settings.update_setting("storage_max_upload_size_mb", "1")

      view = open(conn, user)

      input =
        drop(view, [%{name: "huge.png", content: :binary.copy("x", 1_500_000), type: "image/png"}])

      render_upload(input, "huge.png", 0)
      html = render(view)

      assert html =~ "huge.png"
      assert html =~ "Larger than the 1 MB upload limit."
      assert entries(view) == []
      assert stored_count(user) == 0
    end
  end

  describe "no room left in the library" do
    setup %{user: user} do
      {:ok, _} = Settings.update_boolean_setting("storage_user_libraries_enabled", true)
      previous = Application.get_env(:phoenix_kit, :storage_quota)
      Application.put_env(:phoenix_kit, :storage_quota, fn _owner -> 1 end)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:phoenix_kit, :storage_quota, previous),
          else: Application.delete_env(:phoenix_kit, :storage_quota)
      end)

      slug = "quota#{System.unique_integer([:positive])}"

      library =
        Repo.insert!(%Library{
          name: slug,
          kind: "user",
          owner_uuid: user.uuid,
          visibility: "private",
          key_prefix: slug,
          slug: slug
        })

      %{library: library}
    end

    # The refusal used to read as a server fault, and the flash as missing buckets.
    test "the upload says so, and sends nobody to the storage settings",
         %{conn: conn, user: user, library: library} do
      {:ok, view, _html} =
        live(log_in_user(conn, user), Routes.path("/admin/libraries/#{library.uuid}"))

      input = drop(view, files(["photo.png"]))
      render_upload(input, "photo.png")
      html = settle(view)

      assert html =~ "photo.png"
      assert html =~ "There is no storage left for this library."
      assert html =~ "1 file was not stored"
      refute html =~ "No storage buckets configured"
      refute html =~ "The server could not save it."
      assert stored_count(user) == 0
    end
  end

  describe "received, but not stored" do
    test "the file is kept, listed with why, still listed after a reload, and Retry stores it",
         %{conn: conn, user: user} do
      view = open(conn, user)
      storage_off()

      input = drop(view, files(["receipt.png"]))
      render_upload(input, "receipt.png")
      html = settle(view)

      assert html =~ "1 file did not upload"
      assert html =~ "receipt.png"
      assert html =~ "No storage is set up to receive files."
      assert [%{status: "failed"}] = UploadInbox.list(user.uuid)

      # A reload is a new LiveView: the problem lives on disk, not in a socket.
      view = open(build_conn(), user)
      assert render(view) =~ "receipt.png"

      storage_on()
      view |> element("button[phx-click=retry_upload]") |> render_click()
      html = settle(view)

      assert stored_count(user) == 1
      refute html =~ "did not upload"
      assert UploadInbox.list(user.uuid) == []
    end

    test "with no storage, the flash says that", %{conn: conn, user: user} do
      view = open(conn, user)
      storage_off()
      render_upload(drop(view, files(["receipt.png"])), "receipt.png")
      settle(view)

      assert has_element?(view, "#flash-error", "No storage is set up to receive files.")
    end

    test "a write that fails is not blamed on missing storage", %{conn: conn, user: user} do
      # A plain file where the bucket expects its folder: every write fails.
      blocked = Path.join(System.tmp_dir!(), "pk_blocked_#{System.unique_integer([:positive])}")
      File.write!(blocked, "")
      on_exit(fn -> File.rm(blocked) end)
      Repo.update_all(Storage.Bucket, set: [endpoint: blocked])
      :persistent_term.erase(@buckets_cache)

      view = open(conn, user)
      render_upload(drop(view, files(["receipt.png"])), "receipt.png")
      settle(view)

      assert has_element?(view, "#flash-error", "The server could not save it.")
      refute render(view) =~ "No storage buckets configured"
    end

    test "when some are stored, the flash counts the rest and gives their reason", %{
      conn: conn,
      user: user
    } do
      [_good, path] =
        for name <- ["good.png", "cursed.png"] do
          # One file each: the inbox takes the one it is given.
          src = Path.join(System.tmp_dir!(), "pk_partial_#{System.unique_integer([:positive])}")
          File.write!(src, "kept bytes #{name} #{System.unique_integer()}")

          {:ok, item, path} =
            UploadInbox.put(user.uuid, src, %{client_name: name, client_size: 1})

          UploadInbox.fail(user.uuid, item.id, "first try failed")
          path
        end

      # Bytes that cannot be read: the hash in the store raises on a directory.
      File.rm!(path)
      File.mkdir_p!(path)

      view = open(conn, user)
      view |> element("button[phx-click=retry_all_uploads]") |> render_click()
      settle(view)

      assert has_element?(view, "#flash-warning", "1 file uploaded")
      assert has_element?(view, "#flash-warning", "1 failed")
      assert has_element?(view, "#flash-warning", "The server ran into an error while saving it.")
      refute render(view) =~ "missing storage buckets"
    end

    test "with only duplicates stored, a failure is still counted and given its reason", %{
      conn: conn,
      user: user
    } do
      content = "kept bytes #{System.unique_integer()}"
      view = open(conn, user)
      twin = %{name: "same.png", content: content, type: "image/png"}
      render_upload(drop(view, [twin]), "same.png")
      settle(view)

      [_twin, path] =
        for name <- ["same.png", "cursed.png"] do
          src = Path.join(System.tmp_dir!(), "pk_dup_#{System.unique_integer([:positive])}")
          File.write!(src, content)

          {:ok, item, path} =
            UploadInbox.put(user.uuid, src, %{client_name: name, client_size: byte_size(content)})

          UploadInbox.fail(user.uuid, item.id, "first try failed")
          path
        end

      File.rm!(path)
      File.mkdir_p!(path)

      view = open(build_conn(), user)
      view |> element("button[phx-click=retry_all_uploads]") |> render_click()
      settle(view)

      assert has_element?(view, "#flash-warning", "1 duplicate file")
      assert has_element?(view, "#flash-warning", "1 failed")
      assert has_element?(view, "#flash-warning", "The server ran into an error while saving it.")
    end

    test "Discard lets go of the kept bytes", %{conn: conn, user: user} do
      view = open(conn, user)
      storage_off()
      render_upload(drop(view, files(["gone.png"])), "gone.png")
      settle(view)

      view |> element("button[phx-click=discard_upload]") |> render_click()

      refute render(view) =~ "gone.png"
      assert UploadInbox.list(user.uuid) == []
    end
  end

  describe "an upload belongs to the library it was dropped on" do
    alias PhoenixKit.Modules.Storage.Libraries
    alias PhoenixKit.Users.{Auth, Permissions, Roles}
    alias PhoenixKit.Users.Auth.Scope

    defp librarian! do
      {:ok, _} = Settings.update_boolean_setting("storage_user_libraries_enabled", true)
      n = System.unique_integer([:positive])
      {:ok, role} = Roles.create_role(%{name: "Librarians #{n}"})

      for key <- ~w(media storage storage.create_library),
          do: {:ok, _} = Permissions.grant_permission(role.uuid, key)

      {:ok, user} =
        Auth.register_user(%{
          "email" => "librarian-#{n}@example.com",
          "password" => "ValidPassword123!"
        })

      {:ok, user} = Auth.admin_confirm_user(user)
      {:ok, _} = Roles.assign_role(user, role.name)
      Repo.get!(Auth.User, user.uuid)
    end

    test "a kept upload from a private library is not offered in Media, and Retry stores it in its library",
         %{conn: conn} do
      user = librarian!()

      {:ok, library} =
        Libraries.create_user_library(Scope.for_user(user), %{
          "name" => "Private #{System.unique_integer([:positive])}"
        })

      {:ok, view, _html} =
        live(log_in_user(conn, user), Routes.path("/admin/media/my/#{library.slug}"))

      storage_off()
      render_upload(drop(view, files(["secret.png"])), "secret.png")
      html = settle(view)

      assert html =~ "secret.png"
      assert [%{dest: %{library_uuid: dest}}] = UploadInbox.list(user.uuid)
      assert dest == to_string(library.uuid)

      # Media is another library: the panel there does not carry it.
      media = open(build_conn(), user)
      refute render(media) =~ "secret.png"

      # The library's own page lists it, and Retry keeps it there.
      {:ok, again, _} =
        live(log_in_user(build_conn(), user), Routes.path("/admin/media/my/#{library.slug}"))

      assert render(again) =~ "secret.png"
      storage_on()
      again |> element("button[phx-click=retry_upload]") |> render_click()
      settle(again)

      assert [stored] = Repo.all(from(f in Storage.File, where: f.user_uuid == ^user.uuid))
      assert to_string(stored.library_uuid) == to_string(library.uuid)
      assert UploadInbox.list(user.uuid) == []
    end

    test "Retry from a stale panel leaves an upload another tab has taken alone", %{
      conn: conn,
      user: user
    } do
      view = open(conn, user)
      storage_off()
      render_upload(drop(view, files(["busy.png"])), "busy.png")
      settle(view)
      assert [%{id: id}] = UploadInbox.list(user.uuid)

      # Another tab takes it; this panel is now stale.
      other = spawn(fn -> Process.sleep(:infinity) end)
      on_exit(fn -> Process.exit(other, :kill) end)
      {:ok, _} = UploadInbox.claim(user.uuid, id, nil, other)

      storage_on()
      view |> element("button[phx-click=retry_upload]") |> render_click()
      settle(view)

      assert stored_count(user) == 0, "not stored twice, not taken from its holder"
      assert {:ok, _} = UploadInbox.path(user.uuid, id)
      assert {:error, :busy} = UploadInbox.discard(user.uuid, id)
    end
  end

  describe "received, but never finished" do
    test "an inbox item nobody finished reads as interrupted and Retry stores it", %{
      conn: conn,
      user: user
    } do
      src = Path.join(System.tmp_dir!(), "pk_interrupted_#{System.unique_integer([:positive])}")
      File.write!(src, "interrupted-#{System.unique_integer()}")

      {:ok, item, _path} =
        UploadInbox.put(user.uuid, src, %{
          client_name: "halfway.png",
          client_type: "image/png",
          client_size: 20
        })

      meta = Path.join([UploadInbox.root(), user.uuid, item.id <> ".json"])
      map = meta |> File.read!() |> JSON.decode!()
      File.write!(meta, JSON.encode!(%{map | "received_at" => map["received_at"] - 600}))

      view = open(conn, user)
      html = render(view)
      assert html =~ "halfway.png"
      assert html =~ "Saving was interrupted"

      view |> element("button[phx-click=retry_upload]") |> render_click()
      settle(view)

      assert stored_count(user) == 1
      assert UploadInbox.list(user.uuid) == []
    end
  end

  test "a store that raises is one failed upload, not a dead LiveView", %{
    conn: conn,
    user: user
  } do
    src = Path.join(System.tmp_dir!(), "pk_raises_#{System.unique_integer([:positive])}")
    File.write!(src, "x")

    {:ok, item, path} =
      UploadInbox.put(user.uuid, src, %{client_name: "cursed.png", client_size: 1})

    UploadInbox.fail(user.uuid, item.id, "first try failed")

    # Bytes that cannot be read: the hash in the store raises on a directory.
    File.rm!(path)
    File.mkdir_p!(path)

    view = open(conn, user)
    view |> element("button[phx-click=retry_upload]") |> render_click()
    html = settle(view)

    assert Process.alive?(view.pid)
    assert html =~ "cursed.png"
    assert html =~ "The server ran into an error while saving it."
  end
end
