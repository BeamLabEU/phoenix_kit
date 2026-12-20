defmodule PhoenixKit.Modules.Storage.OfflineFolders do
  @moduledoc """
  A media folder made available offline: what a device downloads to show the
  folder's pictures, and their drawings, with no connection.

  `manifest/3` answers, for one person and one folder (and, when asked, every
  folder below it), the pictures they may see there with the sizes the grid
  and the viewer use (`grid_variants/0`, `viewer_variants/0`), each as a URL
  with its version, and the Etcher drawing of every picture. The browser
  (`PhoenixKitOffline.packs.download/2` in `phoenix_kit.js`) downloads that
  into a cache of the person's own, a few files at a time, and the offline
  service worker (`PhoenixKit.Offline`) answers the pictures' URLs from it.

  A folder over the limits is refused before anything is downloaded: at most
  `max_files/0` pictures and `max_bytes/0` bytes (settings
  `storage_offline_max_files`, default #{300}, and `storage_offline_max_mb`,
  default #{1024}). The device also checks its own free space before it starts.

  Offered to a person while `enabled_for?/1`: offline mode is on for them
  (`PhoenixKit.Offline.available_for?/1`: the site switch on Settings →
  General, and the person in the roles it is limited to) and the setting
  `storage_offline_folders` is (on by default). `enabled?/0` is the site's
  half alone.

  Who may: whoever can open the folder in Media. A site library needs the
  `media` permission, and a restricted viewer (no `media.view_all`) gets only
  their own pictures, as the browser lists them; a user library needs a role
  in it. Only pictures: videos and documents are left out.
  """

  import Ecto.Query, warn: false

  alias PhoenixKit.Annotations
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{AnnotationThumbnail, FileInstance, Libraries, URLSigner}
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.MediaCanvasViewer

  @default_max_files 300
  @default_max_mb 1024
  @max_files_ceiling 2000
  @max_mb_ceiling 10_240

  # What the grid shows (`MediaThumbnail.resolve_url/2`, :card and :thumb),
  # in its order: the first one a file has is downloaded.
  @card_order ~w(burned thumbnail_annotated small_square small medium thumbnail original)
  @thumb_order ~w(thumbnail_annotated thumbnail_square thumbnail small original)
  # What the viewer climbs (`MediaCanvasViewer.tessera_ladder/1`), all of it.
  @viewer_variants ~w(small medium large)

  @doc "Whether folders can be made available offline on this site (for anyone)."
  @spec enabled?() :: boolean()
  def enabled? do
    PhoenixKit.Offline.available?() and setting_on?()
  end

  @doc """
  Whether the person of `scope` may make folders available offline: the
  site's half (`enabled?/0`) and offline mode's roles
  (`PhoenixKit.Offline.available_for?/1`).
  """
  @spec enabled_for?(Scope.t() | nil) :: boolean()
  def enabled_for?(scope) do
    PhoenixKit.Offline.available_for?(scope) and setting_on?()
  end

  @doc "The setting alone (`storage_offline_folders`, on by default), for the settings page."
  @spec setting_on?() :: boolean()
  def setting_on? do
    Settings.get_setting_cached("storage_offline_folders", "true") != "false"
  rescue
    _ -> true
  catch
    :exit, _ -> true
  end

  @doc "The most pictures one offline folder may hold (`storage_offline_max_files`)."
  @spec max_files() :: pos_integer()
  def max_files,
    do: positive_setting("storage_offline_max_files", @default_max_files, @max_files_ceiling)

  @doc "The most bytes one offline folder may hold (`storage_offline_max_mb`, in MB)."
  @spec max_bytes() :: pos_integer()
  def max_bytes,
    do: positive_setting("storage_offline_max_mb", @default_max_mb, @max_mb_ceiling) * 1_000_000

  defp positive_setting(key, default, ceiling) do
    case Integer.parse(to_string(Settings.get_setting_cached(key, to_string(default)))) do
      {n, _} when n > 0 -> min(n, ceiling)
      _ -> default
    end
  rescue
    _ -> default
  catch
    :exit, _ -> default
  end

  @doc false
  def max_files_ceiling, do: @max_files_ceiling

  @doc false
  def max_mb_ceiling, do: @max_mb_ceiling

  @doc false
  def grid_variants, do: {@card_order, @thumb_order}

  @doc false
  def viewer_variants, do: @viewer_variants

  @doc """
  The download of `folder_uuid` for `scope`. Options: `subfolders: true` adds
  every folder below it.

  `{:ok, manifest}` (a map ready for JSON: `id`, `label`, `files`, `etcher`,
  `count`, `bytes`, `limits`), or:

    * `{:error, :not_found}` — no such folder, or not one this person may open
    * `{:error, :disabled}` — offline folders are off
    * `{:error, {:too_many, count, max}}` / `{:error, {:too_big, bytes, max}}`
  """
  @spec manifest(Scope.t() | nil, String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def manifest(scope, folder_uuid, opts \\ []) do
    subfolders? = Keyword.get(opts, :subfolders, false) == true

    with :ok <- if(enabled_for?(scope), do: :ok, else: {:error, :disabled}),
         {:ok, folder, library, viewer} <- open_folder(scope, folder_uuid),
         {:ok, files} <- pictures(folder, library, viewer, subfolders?),
         entries = entries(files),
         bytes = Enum.reduce(entries, 0, &(&1["bytes"] + &2)),
         :ok <- within_bytes(bytes) do
      {:ok,
       %{
         "id" => pack_id(folder.uuid, subfolders?),
         "kind" => "media_folder",
         "label" => folder.name,
         "folder_uuid" => folder.uuid,
         "subfolders" => subfolders?,
         "count" => length(files),
         "bytes" => bytes,
         "limits" => %{"files" => max_files(), "bytes" => max_bytes()},
         "files" => entries,
         "folders" => pack_folders(folder, library, viewer, subfolders?),
         "photos" => Enum.map(files, &%{"uuid" => &1.uuid, "folder" => &1.folder_uuid}),
         "shapes_url" => Routes.path("/api/media/offline/files/:uuid/shapes"),
         "etcher" => drawings(files, Scope.user_uuid(scope))
       }}
    end
  end

  @doc """
  What a folder holds, before anyone decides: `%{direct: %{count, bytes},
  subtree: %{count, bytes} | nil, subfolders: n, limits: …}`. `subtree` is nil
  when the folder has no folder below it. A count over the limit stops
  counting (`count` is then `max_files() + 1` and `over: true`).
  """
  @spec summary(Scope.t() | nil, String.t()) :: {:ok, map()} | {:error, term()}
  def summary(scope, folder_uuid) do
    with :ok <- if(enabled_for?(scope), do: :ok, else: {:error, :disabled}),
         {:ok, folder, library, viewer} <- open_folder(scope, folder_uuid) do
      subfolders = visible_subfolders(folder, library, viewer)

      {:ok,
       %{
         "folder_uuid" => folder.uuid,
         "label" => folder.name,
         "subfolders" => subfolders,
         "direct" => tally(folder, library, viewer, false),
         "subtree" => if(subfolders > 0, do: tally(folder, library, viewer, true)),
         "limits" => %{"files" => max_files(), "bytes" => max_bytes()}
       }}
    end
  end

  @doc "The pack id of a folder's download (one with subfolders is another pack)."
  @spec pack_id(String.t(), boolean()) :: String.t()
  def pack_id(folder_uuid, subfolders?),
    do: "media-folder:" <> folder_uuid <> if(subfolders?, do: ":tree", else: "")

  # ── access ──────────────────────────────────────────────────────────────

  defp open_folder(%Scope{} = scope, folder_uuid) when is_binary(folder_uuid) do
    with {:ok, uuid} <- Ecto.UUID.cast(folder_uuid),
         %{} = folder <- Storage.get_folder(uuid),
         true <- is_nil(Map.get(folder, :trashed_at)),
         %{} = library <- Libraries.get_library(folder.library_uuid || Libraries.media_uuid()),
         true <- may_open_library?(scope, library),
         viewer = viewer_uuid(scope, library),
         true <- Storage.viewer_can_see_folder?(viewer, folder.uuid, library.uuid) do
      {:ok, folder, library, viewer}
    else
      _ -> {:error, :not_found}
    end
  end

  defp open_folder(_scope, _folder_uuid), do: {:error, :not_found}

  # Media's own rule: a user library is its members' (and an Owner's or
  # Admin's); every other library takes the `media` permission and must be one
  # Media lists for this person (`Libraries.listed_for?/2`: a hidden library a
  # module keeps to itself, `media_listing: :none`, is nobody's, and `:admins`
  # only an Owner's or Admin's).
  defp may_open_library?(scope, %{kind: "user"} = library),
    do: Libraries.can_read_library?(scope, library)

  defp may_open_library?(scope, library),
    do:
      is_nil(library.trashed_at) and Scope.has_module_access?(scope, "media") and
        Libraries.listed_for?(scope, library)

  defp viewer_uuid(_scope, %{kind: "user"}), do: nil
  defp viewer_uuid(scope, library), do: Libraries.media_viewer_uuid(scope, library)

  defp visible_subfolders(folder, library, viewer) do
    folder.uuid
    |> Storage.folder_subtree_uuids(live: true)
    |> Enum.reject(&(&1 == folder.uuid))
    |> Enum.count(&Storage.viewer_can_see_folder?(viewer, &1, library.uuid))
  end

  # ── the pictures ────────────────────────────────────────────────────────

  defp list(folder, library, viewer, subtree?, per_page) do
    Storage.list_files_in_scope(nil,
      folder_uuid: folder.uuid,
      subtree: subtree?,
      library_uuid: library.uuid,
      viewer_uuid: viewer,
      file_type: "image",
      sort: "newest",
      page: 1,
      per_page: per_page
    )
  end

  defp pictures(folder, library, viewer, subtree?) do
    max = max_files()

    case list(folder, library, viewer, subtree?, max + 1) do
      {:error, _} -> {:error, :not_found}
      {_files, total} when total > max -> {:error, {:too_many, total, max}}
      {files, _total} -> {:ok, Enum.filter(files, &(&1.file_type == "image"))}
    end
  end

  defp tally(folder, library, viewer, subtree?) do
    max = max_files()

    case list(folder, library, viewer, subtree?, max + 1) do
      {:error, _} ->
        %{"count" => 0, "bytes" => 0, "over" => false}

      {_files, total} when total > max ->
        %{"count" => total, "bytes" => nil, "over" => true}

      {files, total} ->
        bytes = files |> entries() |> Enum.reduce(0, &(&1["bytes"] + &2))
        %{"count" => total, "bytes" => bytes, "over" => bytes > max_bytes()}
    end
  end

  defp within_bytes(bytes) do
    max = max_bytes()
    if bytes > max, do: {:error, {:too_big, bytes, max}}, else: :ok
  end

  # Every size the grid and the viewer use, once per file, with its version
  # (the `v` of its URL) and its size in bytes.
  defp entries([]), do: []

  defp entries(files) do
    uuids = Enum.map(files, & &1.uuid)

    instances =
      from(fi in FileInstance, where: fi.file_uuid in ^uuids)
      |> PhoenixKit.Config.get_repo().all()
      |> Enum.group_by(& &1.file_uuid)

    libs = files |> Enum.map(& &1.library_uuid) |> Enum.uniq()
    private = libs |> Libraries.private_among() |> MapSet.new()
    annotated = AnnotationThumbnail.enabled_among(libs)

    Enum.flat_map(files, fn file ->
      by_name =
        instances
        |> Map.get(file.uuid, [])
        |> Map.new(&{&1.variant_name, &1})
        |> drop_annotated(file, annotated)

      private? = MapSet.member?(private, to_string(file.library_uuid || Libraries.media_uuid()))

      file
      |> wanted(by_name)
      |> Enum.map(fn name ->
        inst = Map.fetch!(by_name, name)

        %{
          "uuid" => file.uuid,
          "variant" => name,
          "url" => URLSigner.signed_url(file.uuid, name, version: inst, private: private?),
          "v" => URLSigner.version(inst),
          "bytes" => inst.size || 0
        }
      end)
    end)
  end

  defp drop_annotated(by_name, file, annotated) do
    if MapSet.member?(annotated, to_string(file.library_uuid || Libraries.media_uuid())),
      do: by_name,
      else: Map.delete(by_name, "thumbnail_annotated")
  end

  defp wanted(_file, by_name) do
    first = fn order -> Enum.find(order, &Map.has_key?(by_name, &1)) end

    [
      first.(@card_order),
      first.(@thumb_order) | Enum.filter(@viewer_variants, &Map.has_key?(by_name, &1))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  # The folders the page can show offline: this one, and with `subfolders`
  # every folder below it this person can see. The page keeps each one's
  # listing (`MediaOffline`), so a tap into a subfolder works with no
  # connection.
  defp pack_folders(folder, _library, _viewer, false), do: [folder.uuid]

  defp pack_folders(folder, library, viewer, true) do
    below =
      folder.uuid
      |> Storage.folder_subtree_uuids(live: true)
      |> Enum.reject(&(&1 == folder.uuid))
      |> Enum.filter(&Storage.viewer_can_see_folder?(viewer, &1, library.uuid))

    [folder.uuid | below]
  end

  @doc """
  A picture's shapes as a page that worked offline sends them back: read
  (`shapes/2`) and written (`save_shapes/4`) for someone who may draw on it
  where Media shows it (the viewer's rule: `MediaCanvasViewer.annotation_row_writable?/2`).

  `shapes/2` answers `%{"shapes" => list, "revision" => revision}`. The page
  merges its own changes into that list and sends the result back with the
  same `revision`. The list it sends replaces the picture's drawing (a shape
  missing from it is deleted), so a list merged against shapes that have
  changed since must not be written: `save_shapes/4` compares the revision
  with the drawing as it is now, under a lock on the picture, and answers
  `{:error, :conflict}` when something was drawn, changed, deleted or
  commented on meanwhile. The page then reads again and merges again.
  """
  @spec shapes(Scope.t() | nil, String.t()) :: {:ok, map()} | {:error, :not_found}
  def shapes(scope, file_uuid) do
    with {:ok, file} <- writable_file(scope, file_uuid) do
      rows = Annotations.list_for_file_with_previews(file.uuid)

      {:ok,
       %{"shapes" => MediaCanvasViewer.offline_shapes_from(rows), "revision" => revision(rows)}}
    end
  end

  @doc """
  See `shapes/2`. `:ok`, `{:error, :conflict}` (the drawing is no longer at
  `revision`; nothing was written), `{:error, :partial}` (a shape could not be
  written; nothing was) or `{:error, :not_found}`.
  """
  @spec save_shapes(Scope.t() | nil, String.t(), term(), term()) :: :ok | {:error, term()}
  def save_shapes(scope, file_uuid, list, revision) when is_list(list) do
    with {:ok, file} <- writable_file(scope, file_uuid) do
      repo = PhoenixKit.Config.get_repo()

      fn ->
        # Every offline save of this picture waits here for the one before;
        # the revision is then read inside the same transaction as the write.
        repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [
          "pk_offline_shapes:" <> file.uuid
        ])

        rows = Annotations.list_for_file_with_previews(file.uuid)

        # The list is written against `rows`, the drawing the revision was
        # compared with: a viewer's save that lands after this read (it does
        # not take the lock) is not undone. A shape both change is the last
        # writer's, as between two viewers.
        cond do
          not is_binary(revision) or revision != revision(rows) -> repo.rollback(:conflict)
          MediaCanvasViewer.save_shapes(file.uuid, list, scope.user, rows) == :ok -> :ok
          true -> repo.rollback(:partial)
        end
      end
      |> repo.transaction()
      |> case do
        {:ok, :ok} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def save_shapes(_scope, _file_uuid, _list, _revision), do: {:error, :not_found}

  @doc false
  # What `save_shapes/4` compares: every shape of the picture as stored (its
  # drawing, label and when it last changed) and the size of its discussion
  # (`comment_count`, which Etcher's merge reads to keep a shape with
  # comments), in uuid order. Opaque to the page, which only sends it back.
  @spec revision([map()]) :: String.t()
  def revision(rows) when is_list(rows) do
    rows
    |> Enum.map(fn %{annotation: a} = row ->
      {to_string(a.uuid), a.kind, a.geometry, a.style, a.metadata, a.title, a.updated_at,
       Map.get(row, :comment_count, 0), Map.get(row, :master_comment_uuid)}
    end)
    |> Enum.sort()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
    |> binary_part(0, 22)
  end

  defp writable_file(%Scope{} = scope, file_uuid) when is_binary(file_uuid) do
    with true <- enabled_for?(scope),
         {:ok, uuid} <- Ecto.UUID.cast(file_uuid),
         %Storage.File{} = file <- Storage.get_file(uuid),
         true <- is_nil(file.trashed_at) and file.status != "trashed",
         %{} = library <- Libraries.get_library(file.library_uuid || Libraries.media_uuid()),
         true <- may_open_library?(scope, library),
         viewer = viewer_uuid(scope, library),
         true <-
           MediaCanvasViewer.annotation_row_writable?(file, %{
             viewer_uuid: viewer,
             current_user: scope.user
           }) do
      {:ok, file}
    else
      _ -> {:error, :not_found}
    end
  end

  defp writable_file(_scope, _file_uuid), do: {:error, :not_found}

  # The Etcher shapes of each picture, as the viewer hands them to Etcher, under
  # the viewer's offline key for this person (`MediaCanvasViewer.offline_key/2`).
  defp drawings(files, user_uuid) do
    files
    |> Enum.map(fn file ->
      shapes = MediaCanvasViewer.offline_shapes(file.uuid)

      if shapes == [],
        do: nil,
        else: %{
          "key" => MediaCanvasViewer.offline_key_for(file.uuid, user_uuid),
          "shapes" => shapes
        }
    end)
    |> Enum.reject(&is_nil/1)
  rescue
    _ -> []
  end
end
