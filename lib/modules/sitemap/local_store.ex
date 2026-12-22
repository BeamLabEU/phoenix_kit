defmodule PhoenixKit.Modules.Sitemap.LocalStore do
  @moduledoc """
  This server's copy of the published sitemap, on local disk.

  The master copy is in the database (`PhoenixKit.Modules.Sitemap.Store`). This
  process copies the published generation of each host to a local directory and
  then switches the in-memory file list to it in one step (one
  `:persistent_term.put/2`). Requests (`PhoenixKit.Modules.Sitemap.Web.Controller`)
  read only that list and the local files: no database query and no generation per
  request, so a flood of `/sitemap.xml` requests costs a file send each.

  It syncs on boot, when a build broadcasts that it published (`"sitemap:published"`
  on PhoenixKit's PubSub), and every 30 to 60 seconds (one small query of the
  pointer table), which catches a missed broadcast or an unclustered server. A file
  is copied once: one already on disk with the right size is kept, one with the same
  content in the previous generation is copied locally, and only the rest is read
  from the database, one file at a time. The previous generation's directory is kept,
  so a request that started on it can finish; older ones are deleted.

  When nothing is published yet, requests answer 503 and call `notify_missing/0`;
  this process then queues one build (at most once a minute per server; the job is
  unique across the cluster).

  The directory is `config :phoenix_kit, sitemap: [local_dir: "/path"]`, by default
  a directory under `System.tmp_dir!/0` named after the node and repo. It needs no
  persistence: anything missing is copied again from the database.
  """

  use GenServer

  require Logger

  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.SchedulerWorker
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.PubSub.Manager, as: PubSubManager

  @topic "sitemap:published"
  @poll_min_ms 30_000
  @poll_jitter_ms 30_000
  @retry_ms 5_000
  @missing_interval_ms 60_000
  # The index's Cache-Control (an hour), and a little more.
  @previous_window_ms 3_900_000

  @name_re ~r/\A(?:sitemap\.xml|sitemap-[a-z]+\.html|sitemaps\/[A-Za-z0-9_][A-Za-z0-9_.-]*\.xml)\z/
  @host_re ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\z/

  @type file :: %{
          path: String.t(),
          gz_path: String.t(),
          etag: String.t(),
          gz_etag: String.t(),
          content_hash: String.t(),
          byte_size: non_neg_integer(),
          url_count: non_neg_integer(),
          content_type: String.t()
        }

  # ── Requests ────────────────────────────────────────────────────────

  @doc """
  The local file `name` of the set for `host`, falling back to the default set when
  `host` has none of its own. Reads memory only.

  `:unavailable` when this server has no copy yet (just started, or nothing is
  published); `:not_found` when the set has no such file.
  """
  @spec lookup(String.t(), String.t(), atom()) :: {:ok, file()} | :not_found | :unavailable
  def lookup(host, name, server \\ __MODULE__) do
    case :persistent_term.get(key(server), nil) do
      %{hosts: hosts} ->
        case Map.get(hosts, host) || Map.get(hosts, Store.default_host()) do
          %{} = set -> find(set, name)
          nil -> :unavailable
        end

      _ ->
        :unavailable
    end
  end

  # A name the current generation does not have may still be named by the
  # index a crawler fetched before the switch (cached for an hour): for that
  # long, the previous generation's file answers.
  defp find(set, name) do
    case Map.fetch(set.files, name) do
      {:ok, file} ->
        {:ok, file}

      :error ->
        with true <- System.monotonic_time(:millisecond) < set.previous_until,
             {:ok, file} <- Map.fetch(set.previous, name) do
          {:ok, file}
        else
          _ -> :not_found
        end
    end
  end

  @doc """
  Whether the sitemap module is on, as this server last read it (on every sync, and
  at once when it is switched). Falls back to the setting while the server has not
  read it yet. A request reads this, not the settings cache, so a database blip
  just after the cache expired does not turn the sitemap into a 404.
  """
  @spec enabled?(atom()) :: boolean()
  def enabled?(server \\ __MODULE__) do
    case :persistent_term.get(enabled_key(server), nil) do
      enabled when is_boolean(enabled) -> enabled
      nil -> Sitemap.enabled?()
    end
  end

  @doc "Tells every server to read the module's on/off setting again now."
  @spec broadcast_settings_changed() :: :ok
  def broadcast_settings_changed do
    PubSubManager.broadcast(@topic, :sitemap_settings_changed)
    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  @doc "Whether this server has a set of its own for `host` (not the default one)."
  @spec host?(String.t(), atom()) :: boolean()
  def host?(host, server \\ __MODULE__) do
    case :persistent_term.get(key(server), nil) do
      %{hosts: hosts} -> host != Store.default_host() and Map.has_key?(hosts, host)
      _ -> false
    end
  end

  @doc """
  Tells the server a request found nothing to serve. Never blocks and never queries:
  the server decides, at most once a minute, whether to sync or to queue a build.
  """
  @spec notify_missing(atom()) :: :ok
  def notify_missing(server \\ __MODULE__) do
    GenServer.cast(server, :missing)
  end

  @doc "The generation this server serves for each host: `%{host => generation}`."
  @spec generations(atom()) :: %{String.t() => Ecto.UUID.t()}
  def generations(server \\ __MODULE__) do
    case :persistent_term.get(key(server), nil) do
      %{hosts: hosts} -> Map.new(hosts, fn {host, set} -> {host, set.generation} end)
      _ -> %{}
    end
  end

  # ── Builds ──────────────────────────────────────────────────────────

  @doc "Tells every server that `generation` was published."
  @spec broadcast_published(Ecto.UUID.t()) :: :ok
  def broadcast_published(generation) do
    PubSubManager.broadcast(@topic, {:sitemap_published, generation})
    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  # ── Syncing ─────────────────────────────────────────────────────────

  @doc """
  Syncs in the calling process: reads the pointers, copies what changed and switches.

  Options: `:server` (the name whose file list is switched, default this module) and
  `:dir` (default `local_dir/1`). The running server does the same on its own; this
  is for tests and tools.
  """
  @spec sync_now(keyword()) :: {:ok, :synced | :empty} | {:error, term()}
  def sync_now(opts \\ []) do
    server = Keyword.get(opts, :server, __MODULE__)
    dir = Keyword.get_lazy(opts, :dir, fn -> local_dir(server) end)
    with {:ok, enabled} <- read_enabled(), do: put_enabled(server, enabled)
    do_sync(server, dir)
  end

  @doc "Asks the running server to sync now, and waits for it."
  @spec sync(atom(), timeout()) :: {:ok, :synced | :empty} | {:error, term()}
  def sync(server \\ __MODULE__, timeout \\ :infinity) do
    GenServer.call(server, :sync, timeout)
  end

  @doc "Forgets the file list of `server` (tests). Files on disk stay."
  @spec reset(atom()) :: :ok
  def reset(server \\ __MODULE__) do
    :persistent_term.erase(key(server))
    :persistent_term.erase(enabled_key(server))
    :ok
  end

  @doc """
  The local directory of `server`: one per running instance (the OS process id
  is part of the name, so two instances on one machine never share files).
  """
  @spec local_dir(atom()) :: String.t()
  def local_dir(server \\ __MODULE__) do
    Path.join(local_root(), instance_prefix(server) <> System.pid())
  end

  defp local_root do
    case Keyword.get(Application.get_env(:phoenix_kit, :sitemap, []), :local_dir) do
      dir when is_binary(dir) and dir != "" -> dir
      _ -> Path.join(System.tmp_dir!(), "phoenix_kit_sitemap")
    end
  end

  defp instance_prefix(server) do
    repo = PhoenixKit.Config.get(:repo, nil)
    safe_segment("#{node()}-#{inspect(repo)}-#{inspect(server)}") <> "-"
  end

  # Directories an earlier run of this instance left behind (a restart gets a
  # new OS pid). Another live instance's directory is left alone: on Linux its
  # pid is still in /proc; elsewhere only directories untouched for a day go.
  defp remove_stale_instances(server, dir) do
    root = Path.dirname(dir)
    prefix = instance_prefix(server)

    with {:ok, entries} <- File.ls(root) do
      for entry <- entries,
          String.starts_with?(entry, prefix),
          path = Path.join(root, entry),
          path != dir,
          stale_instance?(path, String.replace_prefix(entry, prefix, "")) do
        File.rm_rf(path)
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  # The directory's OS process is gone. Without /proc (macOS), `ps -p` says;
  # without `ps` either, only a directory untouched for a day counts.
  defp stale_instance?(path, pid) do
    cond do
      not Regex.match?(~r/\A\d+\z/, pid) -> false
      File.dir?("/proc/self") -> not File.dir?("/proc/#{pid}")
      System.find_executable("ps") -> process_gone?(pid)
      true -> untouched_for_a_day?(path)
    end
  end

  defp process_gone?(pid) do
    {_, status} = System.cmd("ps", ["-p", pid], stderr_to_stdout: true)
    status != 0
  end

  defp untouched_for_a_day?(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime > 86_400
      _ -> false
    end
  end

  defp safe_segment(term) do
    term |> to_string() |> String.replace(~r/[^A-Za-z0-9._-]+/, "_")
  end

  defp key(server), do: {__MODULE__, server}
  defp enabled_key(server), do: {__MODULE__, server, :enabled}

  defp put_enabled(server, enabled) do
    if :persistent_term.get(enabled_key(server), nil) != enabled do
      :persistent_term.put(enabled_key(server), enabled)
    end

    :ok
  end

  defp do_sync(server, dir) do
    pointers = Store.published_pointers()
    current = current_hosts(server)

    hosts =
      Map.new(pointers, fn %{host: host, generation: generation} ->
        {host, sync_host(dir, host, generation, Map.get(current, host), current)}
      end)

    if hosts != current, do: :persistent_term.put(key(server), %{hosts: hosts})

    keep =
      for set <- Map.values(hosts),
          generation <- [set.generation, set.previous_generation],
          generation != nil,
          into: MapSet.new(),
          do: to_string(generation)

    remove_other_generations(dir, keep)

    {:ok, if(hosts == %{}, do: :empty, else: :synced)}
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  # The same generation, still whole on disk: nothing to do. A file that went
  # missing (a tmp cleaner) is copied again; a new generation is copied, and
  # the one it replaces stays reachable for names it alone has.
  defp sync_host(dir, host, generation, %{generation: generation} = set, current) do
    if intact?(set) do
      set
    else
      %{
        materialize(dir, host, generation, current)
        | previous: set.previous,
          previous_until: set.previous_until,
          previous_generation: set.previous_generation
      }
    end
  end

  defp sync_host(dir, host, generation, nil, current) do
    materialize(dir, host, generation, current)
  end

  defp sync_host(dir, host, generation, old, current) do
    %{
      materialize(dir, host, generation, current)
      | previous: old.files,
        previous_until: System.monotonic_time(:millisecond) + @previous_window_ms,
        previous_generation: old.generation
    }
  end

  defp intact?(set) do
    Enum.all?(set.files, fn {_name, file} ->
      match?({:ok, %{size: size}} when size == file.byte_size, File.stat(file.path)) and
        File.exists?(file.gz_path)
    end)
  end

  defp current_hosts(server) do
    case :persistent_term.get(key(server), nil) do
      %{hosts: hosts} -> hosts
      _ -> %{}
    end
  end

  # Copies one host's set of `generation` into its own directory. Raises on any
  # failure, which leaves the previous file list in place.
  defp materialize(dir, host, generation, current) do
    host_dir = host_dir(host)
    base = Path.join([dir, to_string(generation), host_dir])
    File.mkdir_p!(base)
    local = local_by_hash(current)

    # A published generation always has its index. An empty list means it was
    # deleted while this server was behind: keep what is served, read the
    # pointers again next time.
    listed =
      case Store.list_files(generation, host) do
        [] -> raise "generation #{generation} has no files for host #{inspect(host)}"
        listed -> listed
      end

    {listed, odd} = Enum.split_with(listed, &Regex.match?(@name_re, &1.name))

    # A name no request can ask for (a host source with an unusual name) is
    # left out; it must not stop the rest from being served.
    for meta <- odd, do: Logger.warning("[Sitemap] not serving file #{inspect(meta.name)}")

    files =
      Map.new(listed, fn meta ->
        path = Path.join(base, meta.name)
        gz_path = path <> ".gz"

        unless complete?(path, gz_path, meta) do
          File.mkdir_p!(Path.dirname(path))
          copy_in(path, gz_path, meta, Map.get(local, meta.content_hash))
        end

        {meta.name, file_entry(path, gz_path, meta)}
      end)

    %{
      generation: generation,
      host: host,
      dir: base,
      files: files,
      previous: %{},
      previous_until: 0,
      previous_generation: nil
    }
  end

  defp host_dir(""), do: "_default"

  defp host_dir(host) do
    if Regex.match?(@host_re, host), do: host, else: raise("unexpected host #{inspect(host)}")
  end

  defp complete?(path, gz_path, meta) do
    match?({:ok, %{size: size}} when size == meta.byte_size, File.stat(path)) and
      File.exists?(gz_path)
  end

  # Same content in the generation served now: copy it on this disk. If that
  # copy is itself gone (it may be the very file being repaired), fetch it.
  defp copy_in(path, gz_path, meta, %{path: src, gz_path: src_gz}) when src != path do
    with {:ok, _} <- copy_file(src, path),
         {:ok, _} <- copy_file(src_gz, gz_path),
         true <- complete?(path, gz_path, meta) do
      :ok
    else
      _ -> copy_in(path, gz_path, meta, nil)
    end
  end

  defp copy_in(path, gz_path, meta, %{}), do: copy_in(path, gz_path, meta, nil)

  defp copy_in(path, gz_path, meta, nil) do
    gzip =
      case Store.fetch_gzip(meta.content_hash) do
        {:ok, gzip} -> gzip
        :error -> raise "no stored content for #{meta.name}"
      end

    plain = :zlib.gunzip(gzip)

    if Store.content_hash(plain) != meta.content_hash do
      raise "stored content of #{meta.name} does not match its hash"
    end

    write_atomically(gz_path, gzip)
    write_atomically(path, plain)
  end

  defp copy_file(src, dest) do
    tmp = dest <> ".tmp"

    with {:ok, bytes} <- File.copy(src, tmp),
         :ok <- File.rename(tmp, dest) do
      {:ok, bytes}
    end
  end

  defp write_atomically(path, bytes) do
    tmp = path <> ".tmp"
    File.write!(tmp, bytes)
    File.rename!(tmp, path)
  end

  defp local_by_hash(hosts) do
    for {_host, %{files: files}} <- hosts,
        {_name, file} <- files,
        into: %{},
        do: {file.content_hash, file}
  end

  defp file_entry(path, gz_path, meta) do
    tag = binary_part(meta.content_hash, 0, 32)

    %{
      path: path,
      gz_path: gz_path,
      etag: ~s("#{tag}"),
      gz_etag: ~s("#{tag}-gz"),
      content_hash: meta.content_hash,
      byte_size: meta.byte_size,
      url_count: meta.url_count,
      content_type: content_type(meta.name)
    }
  end

  defp content_type(name) do
    if String.ends_with?(name, ".html"), do: "text/html", else: "application/xml"
  end

  # Generation directories other than the ones served now and just before.
  defp remove_other_generations(dir, keep) do
    case File.ls(dir) do
      {:ok, entries} ->
        for entry <- entries, not MapSet.member?(keep, entry) do
          File.rm_rf(Path.join(dir, entry))
        end

        :ok

      _ ->
        :ok
    end
  end

  # ── The server ──────────────────────────────────────────────────────

  @doc false
  def start_link(opts \\ []) do
    server = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, Keyword.put(opts, :name, server), name: server)
  end

  @impl true
  def init(opts) do
    server = Keyword.fetch!(opts, :name)

    state = %{
      server: server,
      dir: Keyword.get_lazy(opts, :dir, fn -> local_dir(server) end),
      poll?: Keyword.get(opts, :poll, true),
      synced?: false,
      empty?: false,
      queued?: false,
      last_missing: nil,
      timer: nil
    }

    subscribe()
    remove_stale_instances(server, state.dir)
    {:ok, state, {:continue, :sync}}
  end

  @impl true
  def handle_continue(:sync, state), do: {:noreply, run_sync(state)}

  @impl true
  def handle_info(:poll, state), do: {:noreply, run_sync(%{state | timer: nil})}

  def handle_info({:sitemap_published, _generation}, state) do
    {:noreply, run_sync(state)}
  end

  def handle_info(:sitemap_settings_changed, state) do
    {:noreply, run_sync(state)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def handle_call(:sync, _from, state) do
    result = do_sync(state.server, state.dir)
    {:reply, result, after_sync(state, result)}
  end

  @impl true
  def handle_cast(:missing, state) do
    now = System.monotonic_time(:millisecond)

    if state.last_missing && now - state.last_missing < @missing_interval_ms do
      {:noreply, state}
    else
      state = %{state | last_missing: now}

      # Not synced yet, or a file went missing under a request: sync (which
      # copies what is missing). Nothing published: queue the first build.
      if state.synced? and state.empty? do
        {:noreply, queue_build(%{state | queued?: false})}
      else
        {:noreply, run_sync(state)}
      end
    end
  end

  defp run_sync(state) do
    case read_enabled() do
      {:ok, true} ->
        put_enabled(state.server, true)
        after_sync(state, do_sync(state.server, state.dir))

      {:ok, false} ->
        put_enabled(state.server, false)
        schedule(state, poll_interval())

      # The setting could not be read: keep the last answer.
      :error ->
        schedule(state, @retry_ms)
    end
  end

  defp after_sync(state, {:ok, outcome}) do
    state = %{state | synced?: true, empty?: outcome == :empty}
    state = if outcome == :empty, do: queue_build(state), else: %{state | queued?: false}
    schedule(state, poll_interval())
  end

  defp after_sync(state, {:error, reason}) do
    Logger.warning("Sitemap: could not copy the published sitemap: #{inspect(reason)}")
    schedule(state, @retry_ms)
  end

  # Nothing is published (a fresh install, or the first boot after the upgrade):
  # one unique build, whichever server asks first. Retried on the next poll
  # until the job is in (Oban starts after this process on boot).
  defp queue_build(%{queued?: true} = state), do: state

  defp queue_build(state) do
    if Sitemap.get_base_url() != "" do
      case SchedulerWorker.regenerate_now(boot: true) do
        {:ok, _job} -> %{state | queued?: true}
        _ -> state
      end
    else
      state
    end
  rescue
    _ -> state
  catch
    :exit, _ -> state
  end

  defp schedule(%{poll?: false} = state, _ms), do: state

  defp schedule(state, ms) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :poll, ms)}
  end

  defp poll_interval, do: @poll_min_ms + :rand.uniform(@poll_jitter_ms)

  # Not `Sitemap.enabled?/0`: a failed read there is indistinguishable from
  # "off", and would switch a live sitemap off on every database blip.
  # Cached "true" is trusted; anything else is confirmed with a direct read,
  # which raises (rather than answering "off") when the database is down.
  # A cached "true" is trusted; anything else is read from the database with
  # a query that raises when it cannot answer (`Settings.get_setting/1` would
  # say "unset" then, which reads as "off").
  defp read_enabled do
    case PhoenixKit.Settings.get_setting_cached("sitemap_enabled", nil) do
      "true" ->
        {:ok, true}

      _ ->
        case PhoenixKit.Settings.Queries.get_setting_by_key("sitemap_enabled") do
          %{value: value} -> {:ok, value == "true"}
          nil -> {:ok, false}
        end
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  defp subscribe do
    PubSubManager.subscribe(@topic)
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end
end
