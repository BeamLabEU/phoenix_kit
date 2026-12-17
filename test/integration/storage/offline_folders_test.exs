defmodule PhoenixKit.Integration.Storage.OfflineFoldersTest do
  @moduledoc """
  A media folder made available offline (`Storage.OfflineFolders` and its
  JSON route): who may, which pictures and sizes, the subfolders, the limits.
  """
  use PhoenixKitWeb.ConnCase, async: false

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Modules.Storage.{FileInstance, OfflineFolders}
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.{Auth, Permissions, Roles}
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes

  @keys ~w(storage_offline_folders storage_offline_max_files storage_offline_max_mb)

  setup do
    saved = Application.get_env(:phoenix_kit, :offline)
    Application.put_env(:phoenix_kit, :offline, enabled: true)

    on_exit(fn ->
      if saved,
        do: Application.put_env(:phoenix_kit, :offline, saved),
        else: Application.delete_env(:phoenix_kit, :offline)

      Enum.each(@keys, &PhoenixKit.Cache.invalidate(:settings, &1))
    end)

    Enum.each(@keys, &PhoenixKit.Cache.invalidate(:settings, &1))
    :ok
  end

  defp setting!(key, value) do
    {:ok, _} = Settings.update_setting(key, value)
    PhoenixKit.Cache.invalidate(:settings, key)
  end

  defp user!(role \\ nil) do
    {:ok, user} =
      Auth.register_user(%{
        "email" => "offline-#{System.unique_integer([:positive])}@example.com",
        "password" => "ValidPassword123!"
      })

    if role, do: {:ok, _} = Roles.assign_role(user, role)
    Repo.get!(Auth.User, user.uuid)
  end

  defp role!(keys) do
    {:ok, role} = Roles.create_role(%{name: "Offline #{System.unique_integer([:positive])}"})
    for key <- keys, do: {:ok, _} = Permissions.grant_permission(role.uuid, key)
    role.name
  end

  defp scope(user), do: Scope.for_user(Repo.get!(Auth.User, user.uuid))

  defp folder!(attrs) do
    {:ok, folder} = Storage.create_folder(attrs)
    folder
  end

  # A picture with the sizes the grid and the viewer use (each `bytes`).
  defp picture!(folder, owner, opts \\ []) do
    n = System.unique_integer([:positive])
    type = Keyword.get(opts, :type, "image")

    {:ok, file} =
      Repo.insert(%StorageFile{
        original_file_name: "p#{n}.jpg",
        file_name: "p#{n}.jpg",
        mime_type: "image/jpeg",
        file_type: type,
        ext: "jpg",
        file_checksum: "sha256:o-#{n}",
        user_file_checksum: "user-sha256:o-#{n}",
        size: 1024,
        status: "active",
        folder_uuid: folder.uuid,
        user_uuid: owner.uuid
      })

    bytes = Keyword.get(opts, :bytes, 1000)

    for name <- ~w(original small_square small medium large) do
      Repo.insert!(%FileInstance{
        file_uuid: file.uuid,
        variant_name: name,
        file_name: "p#{n}-#{name}.jpg",
        mime_type: "image/jpeg",
        ext: "jpg",
        checksum: String.duplicate("ab", 16) <> "#{n}",
        size: bytes,
        width: 100,
        height: 100,
        processing_status: "completed"
      })
    end

    file
  end

  describe "manifest/3" do
    test "the folder's pictures, with the grid's and the viewer's sizes, versioned" do
      admin = user!("Admin")
      folder = folder!(%{name: "Basement"})
      a = picture!(folder, admin)
      _video = picture!(folder, admin, type: "video")

      assert {:ok, m} = OfflineFolders.manifest(scope(admin), folder.uuid)
      assert m["id"] == "media-folder:" <> folder.uuid
      assert m["label"] == "Basement"
      assert m["count"] == 1

      variants = m["files"] |> Enum.map(& &1["variant"]) |> Enum.sort()
      assert variants == ~w(large medium small small_square)
      refute "original" in variants
      assert Enum.all?(m["files"], &(&1["uuid"] == a.uuid))
      assert Enum.all?(m["files"], &String.contains?(&1["url"], "?v=" <> &1["v"]))
      assert m["bytes"] == 4000
      assert m["etcher"] == []
    end

    test "subfolders only when asked" do
      admin = user!("Admin")
      folder = folder!(%{name: "Site"})
      child = folder!(%{name: "Room", parent_uuid: folder.uuid})
      picture!(folder, admin)
      picture!(child, admin)

      assert {:ok, %{"count" => 1}} = OfflineFolders.manifest(scope(admin), folder.uuid)

      assert {:ok, %{"count" => 2, "id" => id}} =
               OfflineFolders.manifest(scope(admin), folder.uuid, subfolders: true)

      assert id == "media-folder:" <> folder.uuid <> ":tree"
    end

    test "over the limits nothing is offered" do
      admin = user!("Admin")
      folder = folder!(%{name: "Big"})
      picture!(folder, admin, bytes: 400_000)
      picture!(folder, admin, bytes: 400_000)

      setting!("storage_offline_max_files", "1")
      assert {:error, {:too_many, 2, 1}} = OfflineFolders.manifest(scope(admin), folder.uuid)

      setting!("storage_offline_max_files", "300")
      setting!("storage_offline_max_mb", "1")

      assert {:error, {:too_big, 3_200_000, 1_000_000}} =
               OfflineFolders.manifest(scope(admin), folder.uuid)
    end

    test "off: with the foundation off, or the setting" do
      admin = user!("Admin")
      folder = folder!(%{name: "Off"})

      setting!("storage_offline_folders", "false")
      assert {:error, :disabled} = OfflineFolders.manifest(scope(admin), folder.uuid)

      setting!("storage_offline_folders", "true")
      Application.put_env(:phoenix_kit, :offline, enabled: false)
      assert {:error, :disabled} = OfflineFolders.manifest(scope(admin), folder.uuid)
    end

    test "nobody without Media; a restricted viewer gets their own pictures only" do
      admin = user!("Admin")
      plain = user!()
      viewer = user!(role!(~w(media)))
      folder = folder!(%{name: "Shared"})
      picture!(folder, admin)
      mine = picture!(folder, viewer)

      assert {:error, :not_found} = OfflineFolders.manifest(scope(plain), folder.uuid)
      # Not even where a picture of their own is: Media is not theirs to open.
      picture!(folder, plain)
      assert {:error, :not_found} = OfflineFolders.manifest(scope(plain), folder.uuid)
      assert {:error, :not_found} = OfflineFolders.manifest(nil, folder.uuid)
      assert {:error, :not_found} = OfflineFolders.manifest(scope(admin), Ecto.UUID.generate())
      assert {:error, :not_found} = OfflineFolders.manifest(scope(admin), "not-a-uuid")

      assert {:ok, m} = OfflineFolders.manifest(scope(viewer), folder.uuid)
      assert m["count"] == 1
      assert Enum.all?(m["files"], &(&1["uuid"] == mine.uuid))
    end
  end

  describe "summary/2" do
    test "alone and with the subfolders, and which is over" do
      admin = user!("Admin")
      folder = folder!(%{name: "Site"})
      child = folder!(%{name: "Room", parent_uuid: folder.uuid})
      picture!(folder, admin)
      picture!(child, admin)
      picture!(child, admin)

      setting!("storage_offline_max_files", "2")
      assert {:ok, s} = OfflineFolders.summary(scope(admin), folder.uuid)
      assert s["subfolders"] == 1
      assert %{"count" => 1, "bytes" => 4000, "over" => false} = s["direct"]
      assert %{"count" => 3, "over" => true} = s["subtree"]
      assert s["limits"]["files"] == 2
    end

    test "no subfolders: no second choice" do
      admin = user!("Admin")
      folder = folder!(%{name: "Flat"})

      assert {:ok, %{"subtree" => nil, "subfolders" => 0}} =
               OfflineFolders.summary(scope(admin), folder.uuid)
    end
  end

  describe "GET /api/media/offline/folders/:uuid" do
    test "the download for the signed-in person, never cached", %{conn: conn} do
      admin = user!("Admin")
      folder = folder!(%{name: "Route"})
      picture!(folder, admin)

      conn =
        conn
        |> log_in_user(admin)
        |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}"))

      assert %{"count" => 1, "files" => [_ | _]} = json_response(conn, 200)
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    test "summary, subfolders, limits, strangers and the signed-out", %{conn: conn} do
      admin = user!("Admin")
      folder = folder!(%{name: "Route"})
      child = folder!(%{name: "Sub", parent_uuid: folder.uuid})
      picture!(child, admin)

      signed_in = log_in_user(conn, admin)

      assert %{"subfolders" => 1} =
               signed_in
               |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}/summary"))
               |> json_response(200)

      assert %{"count" => 1} =
               signed_in
               |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}?subfolders=1"))
               |> json_response(200)

      setting!("storage_offline_max_files", "1")
      picture!(child, admin)

      assert %{"error" => "too_many", "count" => 2, "max" => 1} =
               signed_in
               |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}?subfolders=1"))
               |> json_response(422)

      assert %{"error" => "not_found"} =
               conn
               |> log_in_user(user!())
               |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}"))
               |> json_response(404)

      assert conn
             |> get(Routes.path("/api/media/offline/folders/#{folder.uuid}"))
             |> json_response(401)
    end
  end
end
