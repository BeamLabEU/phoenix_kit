defmodule PhoenixKit.Modules.Sitemap.Store do
  @moduledoc """
  The sitemap's master copy in the database.

  Each build is a **generation** (`Store.Generation`). The job writes every file of
  it (`put_file/5`), checks it, and then moves the **published pointer** of each host
  to it in one short transaction (`publish/2`). Servers read the pointer, never the
  newest generation, so a build that is still running or that failed is never served.

  A file's bytes are stored gzipped once per distinct content (`Store.Blob`, keyed by
  the sha256 of the uncompressed bytes): a file that did not change since the last
  build is carried forward by its hash, without sending its body again.

  Nothing here runs on a request. `PhoenixKit.Modules.Sitemap.LocalStore` copies the
  published generation to each server's disk, and the controller serves from there.

  Plan: `dev_docs/plans/2026-12-22-sitemap-storage.md`.
  """

  import Ecto.Query

  require Logger

  alias PhoenixKit.Modules.Sitemap.Store.Blob
  alias PhoenixKit.Modules.Sitemap.Store.File, as: StoredFile
  alias PhoenixKit.Modules.Sitemap.Store.Generation
  alias PhoenixKit.Modules.Sitemap.Store.Published
  alias PhoenixKit.RepoHelper

  @default_host ""

  # How long a replaced generation stays: a crawler may hold the old index for
  # the hour its Cache-Control allows, and must still find the files it names.
  @superseded_retention_seconds 2 * 3600
  # A build that never finished (the node died) or failed.
  @building_retention_seconds 24 * 3600
  @failed_retention_seconds 7 * 24 * 3600
  # A blob no file names any more. The grace keeps one a running build has just
  # touched or inserted but not yet named.
  @blob_grace_seconds 3600
  # Longer than the build job's timeout.
  @stuck_after_seconds 70 * 60

  @type meta :: %{
          host: String.t(),
          name: String.t(),
          content_hash: String.t(),
          byte_size: non_neg_integer(),
          url_count: non_neg_integer()
        }

  @doc "The host key of the default set (every host that has no set of its own)."
  @spec default_host() :: String.t()
  def default_host, do: @default_host

  @doc "The sha256 of `content`, lowercase hex: the key of its blob and its ETag."
  @spec content_hash(iodata()) :: String.t()
  def content_hash(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

  # ── Writing a generation ────────────────────────────────────────────

  @doc "Starts a generation. Returns its uuid."
  @spec start_generation() :: {:ok, Ecto.UUID.t()} | {:error, term()}
  def start_generation do
    case repo().insert(%Generation{status: "building", started_at: now(), metadata: %{}}) do
      {:ok, %Generation{uuid: uuid}} -> {:ok, uuid}
      {:error, _} = error -> error
    end
  end

  @doc """
  Stores one file of `generation`. The body is sent only when no blob with the same
  content exists yet; otherwise the existing blob is touched and named again.
  """
  @spec put_file(Ecto.UUID.t(), String.t(), String.t(), iodata(), non_neg_integer()) ::
          {:ok, meta()}
  def put_file(generation, host, name, content, url_count)
      when is_binary(host) and is_binary(name) do
    content = IO.iodata_to_binary(content)
    hash = content_hash(content)
    size = byte_size(content)
    at = now()

    {touched, _} =
      repo().update_all(from(b in Blob, where: b.content_hash == ^hash), set: [touched_at: at])

    if touched == 0 do
      repo().insert_all(
        Blob,
        [
          %{
            uuid: UUIDv7.generate(),
            content_hash: hash,
            body: :zlib.gzip(content),
            byte_size: size,
            inserted_at: at,
            touched_at: at
          }
        ],
        on_conflict: [set: [touched_at: at]],
        conflict_target: :content_hash
      )
    end

    meta = %{host: host, name: name, content_hash: hash, byte_size: size, url_count: url_count}

    # A name written twice in one build (two groups with one slug) keeps the
    # last write, as the files on disk used to.
    repo().insert_all(
      StoredFile,
      [Map.merge(meta, %{uuid: UUIDv7.generate(), generation_uuid: generation, inserted_at: at})],
      on_conflict: {:replace, [:content_hash, :byte_size, :url_count]},
      conflict_target: [:generation_uuid, :host, :name]
    )

    {:ok, meta}
  end

  @doc """
  Marks `generation` failed and deletes its files. The row stays (with `error`) so
  the admin page can say why the last build was not published.
  """
  @spec fail_generation(Ecto.UUID.t(), term(), map()) :: :ok
  def fail_generation(generation, reason, metadata \\ %{}) do
    repo = repo()

    # A publish whose commit reached the database but whose answer did not
    # (a timeout at commit) must not lose the files it published. Under the
    # publish lock, so a publish still committing is waited for.
    {:ok, :ok} =
      repo.transaction(fn ->
        repo.query!("SELECT pg_advisory_xact_lock($1)", [lock_key()])

        if repo.exists?(from(p in Published, where: p.generation_uuid == ^generation)) do
          :ok
        else
          mark_failed(generation, reason, metadata)
        end
      end)

    :ok
  end

  defp mark_failed(generation, reason, metadata) do
    repo().delete_all(from(f in StoredFile, where: f.generation_uuid == ^generation))

    repo().update_all(from(g in Generation, where: g.uuid == ^generation),
      set: [
        status: "failed",
        error: describe(reason),
        metadata: metadata,
        finished_at: now()
      ]
    )

    :ok
  end

  @doc """
  Publishes `generation` for every host in `hosts`, in one transaction.

  Pointers of hosts that are not in `hosts` are removed (a domain that left the
  provider). A generation older than the one already published for the default host
  is not published (two builds overlapped, and the newer one finished first): it is
  marked superseded and `{:ok, :superseded}` is returned.

  `stats` (`:url_count`, `:file_count`, `:metadata`) is recorded on the row.

  A generation with no URL is refused (`{:error, :empty_after_non_empty}`) while
  the published one has some, unless `allow_empty: true` (a noindex site, or an
  admin who asked for it). The check runs under the same lock as the switch, so a
  build that finished in between is taken into account.
  """
  @spec publish(Ecto.UUID.t(), [String.t()], map(), keyword()) ::
          {:ok, :published | :superseded} | {:error, term()}
  def publish(generation, hosts, stats \\ %{}, opts \\ []) do
    hosts = Enum.uniq(hosts)
    repo = repo()

    repo.transaction(fn ->
      repo.query!("SELECT pg_advisory_xact_lock($1)", [lock_key()])
      at = now()

      current =
        repo.all(from(p in Published, select: p.generation_uuid))
        |> Enum.uniq()

      cond do
        Enum.any?(current, &newer?(&1, generation)) ->
          repo.update_all(from(g in Generation, where: g.uuid == ^generation),
            set: [status: "superseded", finished_at: at, superseded_at: at] ++ stat_fields(stats)
          )

          :superseded

        Map.get(stats, :url_count) == 0 and not Keyword.get(opts, :allow_empty, false) and
            published_url_count(repo) > 0 ->
          repo.rollback(:empty_after_non_empty)

        true ->
          switch(repo, generation, hosts, current, stats, at)
      end
    end)
  end

  defp published_url_count(repo) do
    repo.one(
      from(g in Generation,
        join: p in Published,
        on: p.generation_uuid == g.uuid,
        where: p.host == ^@default_host,
        select: g.url_count
      )
    ) || 0
  end

  defp switch(repo, generation, hosts, current, stats, at) do
    for host <- hosts do
      repo.insert_all(
        Published,
        [%{uuid: UUIDv7.generate(), host: host, generation_uuid: generation, published_at: at}],
        on_conflict: [set: [generation_uuid: generation, published_at: at]],
        conflict_target: :host
      )
    end

    repo.delete_all(from(p in Published, where: p.host not in ^hosts))

    repo.update_all(
      from(g in Generation,
        where: g.uuid in ^current and g.uuid != ^generation and g.status == "published"
      ),
      set: [status: "superseded", superseded_at: at]
    )

    repo.update_all(from(g in Generation, where: g.uuid == ^generation),
      set: [status: "published", finished_at: at, published_at: at] ++ stat_fields(stats)
    )

    :published
  end

  defp stat_fields(stats) do
    Enum.flat_map([:url_count, :file_count, :metadata], fn key ->
      case Map.fetch(stats, key) do
        {:ok, value} -> [{key, value}]
        :error -> []
      end
    end)
  end

  # v7 uuids sort by creation time as strings.
  defp newer?(a, b), do: to_string(a) > to_string(b)

  # One publish at a time per schema (two installs may share a database).
  defp lock_key do
    :erlang.phash2({:phoenix_kit_sitemap_publish, PhoenixKit.Config.get(:prefix, "public")})
  end

  @doc """
  Deletes what is no longer needed: generations replaced more than two hours ago,
  failed ones after a week, builds that never finished after a day, and blobs no
  file names. Never touches a published generation.
  """
  @spec collect_garbage() :: :ok
  def collect_garbage do
    at = now()
    published = from(p in Published, select: p.generation_uuid)

    repo().delete_all(
      from(g in Generation,
        where: g.uuid not in subquery(published),
        where:
          (g.status == "superseded" and g.superseded_at < ^ago(at, @superseded_retention_seconds)) or
            (g.status == "failed" and g.started_at < ^ago(at, @failed_retention_seconds)) or
            (g.status == "building" and g.started_at < ^ago(at, @building_retention_seconds))
      )
    )

    repo().delete_all(
      from(b in Blob,
        as: :blob,
        where: b.touched_at < ^ago(at, @blob_grace_seconds),
        where:
          not exists(
            from(f in StoredFile,
              where: f.content_hash == parent_as(:blob).content_hash,
              select: 1
            )
          )
      )
    )

    :ok
  rescue
    error ->
      Logger.warning("Sitemap: clean-up of old generations failed: #{Exception.message(error)}")
      :ok
  catch
    :exit, reason ->
      Logger.warning("Sitemap: clean-up of old generations failed: #{inspect(reason)}")
      :ok
  end

  # ── Reading ─────────────────────────────────────────────────────────

  @doc "The published generation of each host: `[%{host: _, generation: _}]`."
  @spec published_pointers() :: [%{host: String.t(), generation: Ecto.UUID.t()}]
  def published_pointers do
    repo().all(from(p in Published, select: %{host: p.host, generation: p.generation_uuid}))
  end

  @doc "Every file of `generation`, all hosts (metadata only, no bodies)."
  @spec list_files(Ecto.UUID.t()) :: [meta()]
  def list_files(generation) do
    repo().all(
      from(f in StoredFile,
        where: f.generation_uuid == ^generation,
        order_by: [f.host, f.name],
        select: %{
          host: f.host,
          name: f.name,
          content_hash: f.content_hash,
          byte_size: f.byte_size,
          url_count: f.url_count
        }
      )
    )
  end

  @doc "The files of `generation` for `host` (metadata only, no bodies)."
  @spec list_files(Ecto.UUID.t(), String.t()) :: [meta()]
  def list_files(generation, host) do
    repo().all(
      from(f in StoredFile,
        where: f.generation_uuid == ^generation and f.host == ^host,
        order_by: f.name,
        select: %{
          host: f.host,
          name: f.name,
          content_hash: f.content_hash,
          byte_size: f.byte_size,
          url_count: f.url_count
        }
      )
    )
  end

  @doc "The gzipped bytes stored for `content_hash`."
  @spec fetch_gzip(String.t()) :: {:ok, binary()} | :error
  def fetch_gzip(content_hash) do
    case repo().one(from(b in Blob, where: b.content_hash == ^content_hash, select: b.body)) do
      body when is_binary(body) -> {:ok, body}
      nil -> :error
    end
  end

  @doc """
  The uncompressed content of the published file `name` of `host` (`""` for the
  default set), read from the database. For tools and the admin page; requests are
  served from the local copy.
  """
  @spec read_published(String.t(), String.t()) :: {:ok, binary()} | :error
  def read_published(host \\ @default_host, name) do
    query =
      from(p in Published,
        join: f in StoredFile,
        on: f.generation_uuid == p.generation_uuid and f.host == p.host,
        join: b in Blob,
        on: b.content_hash == f.content_hash,
        where: p.host == ^host and f.name == ^name,
        select: b.body
      )

    case repo().one(query) do
      body when is_binary(body) -> {:ok, :zlib.gunzip(body)}
      nil -> :error
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  @doc "The names of the published files of `host` (`[]` when nothing is published)."
  @spec published_names(String.t()) :: [String.t()]
  def published_names(host \\ @default_host) do
    repo().all(
      from(p in Published,
        join: f in StoredFile,
        on: f.generation_uuid == p.generation_uuid and f.host == p.host,
        where: p.host == ^host,
        order_by: f.name,
        select: f.name
      )
    )
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  @doc "The hosts that have a published set, the default `\"\"` included."
  @spec published_hosts() :: [String.t()]
  def published_hosts do
    repo().all(from(p in Published, order_by: p.host, select: p.host))
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  @doc """
  The generation published for the default host, or `nil`: its uuid, when it was
  published, and its URL and file counts.
  """
  @spec published_generation() :: Generation.t() | nil
  def published_generation do
    repo().one(
      from(g in Generation,
        join: p in Published,
        on: p.generation_uuid == g.uuid,
        where: p.host == ^@default_host,
        select: g
      )
    )
  end

  @doc """
  The generation that was published before `generation`: the newest older one that
  was ever published (a build superseded before its publish has no `published_at`).
  `nil` when there is none, or when the clean-up has already removed it.
  """
  @spec previous_published_generation(Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def previous_published_generation(generation) do
    repo().one(
      from(g in Generation,
        where: g.uuid < ^generation and not is_nil(g.published_at),
        order_by: [desc: g.uuid],
        limit: 1,
        select: g.uuid
      )
    )
  end

  @doc """
  When the published file `name` of `host` was published, and its size, or `:error`.
  """
  @spec published_file_stat(String.t(), String.t()) ::
          {:ok, NaiveDateTime.t(), non_neg_integer()} | :error
  def published_file_stat(host, name) do
    repo().one(
      from(p in Published,
        join: f in StoredFile,
        on: f.generation_uuid == p.generation_uuid and f.host == p.host,
        where: p.host == ^host and f.name == ^name,
        select: {p.published_at, f.byte_size}
      )
    )
    |> case do
      {at, size} -> {:ok, at, size}
      nil -> :error
    end
  end

  @doc """
  The newest build that failed after the published generation was built, or `nil`:
  what the admin page warns about. A build still marked `building` long after any
  job could have run (its process was killed) counts as failed.
  """
  @spec latest_failure() :: Generation.t() | nil
  def latest_failure do
    published = published_generation()
    stuck_before = ago(now(), @stuck_after_seconds)

    query =
      from(g in Generation,
        where: g.status == "failed" or (g.status == "building" and g.started_at < ^stuck_before),
        order_by: [desc: g.uuid],
        limit: 1
      )

    query =
      if published, do: where(query, [g], g.uuid > ^published.uuid), else: query

    repo().one(query)
  end

  @doc false
  # Whether the repo runs under the Ecto SQL sandbox (tests), where a process
  # cannot get a connection of its own.
  @spec sandboxed?() :: boolean()
  def sandboxed? do
    Keyword.get(repo().config(), :pool) == Ecto.Adapters.SQL.Sandbox
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason, limit: 20, printable_limit: 2000)

  defp ago(at, seconds), do: NaiveDateTime.add(at, -seconds, :second)

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

  defp repo, do: RepoHelper.repo()
end
