defmodule PhoenixKit.Modules.Storage.TempFiles do
  @moduledoc """
  Where storage processing puts its temporary files, and how they are removed
  when the code that made them never got to.

  Every temp file of the processing path (the downloaded original, its
  renditions, a developed raw file, a PDF page) is made by `path/2`, under
  `System.tmp_dir!()/phoenix_kit/`:

    * inside a job's own directory (`with_job_dir/2`,
      `phoenix_kit/jobs/<name>/`) while the calling process, or a task that
      `adopt/1`ed it, runs one. The directory is emptied when an attempt
      starts and removed when it ends;
    * directly in `phoenix_kit/` otherwise.

  Each caller still removes its own files in an `after`. That does not run
  when the process is killed (an Oban timeout, a linked process's exit, the
  node going down), which is what this module is for: a killed job's
  directory is removed by `ProcessFileJob`'s telemetry handler, by its next
  attempt, and by `sweep/1`, which `TempFiles.Sweeper` runs at boot and every
  hour on each node (a temp dir is per machine, so an Oban cron, which runs on
  one node, would not do).

  `sweep/1` removes what is older than `config :phoenix_kit,
  :temp_file_max_age` (milliseconds, default 3 hours): a job directory when
  no process on this node owns it and nothing in it changed for that long, a
  loose file in `phoenix_kit/` by its modification time, and the
  `phoenix_kit_<16 hex>` / `phoenix_kit_variant_<16 hex>` / `phoenix_kit_pdf_<16
  hex>` files older releases left directly in the temp dir. Nothing else in the
  temp dir is touched (another module's `phoenix_kit_photos_*` directories
  among them).
  """

  require Logger

  @key {__MODULE__, :dir}
  @registry PhoenixKit.Modules.Storage.TempFiles.Registry
  @default_max_age :timer.hours(3)

  # What releases before the temp root existed wrote directly into the temp
  # dir: `Manager`'s originals, `VariantGenerator`'s renditions and its PDF
  # pages. Exactly 16 hex digits, so no other name can match.
  @legacy ~r/\Aphoenix_kit_(?:variant_|pdf_)?[0-9a-f]{16}(?:[.-][A-Za-z0-9.-]*)?\z/

  @doc "The registry `with_job_dir/2` records its owner in (a child of `PhoenixKit.Supervisor`)."
  def registry, do: @registry

  @doc "`System.tmp_dir!()/phoenix_kit`, the directory everything here lives under."
  @spec root() :: Path.t()
  def root, do: Path.join(System.tmp_dir!(), "phoenix_kit")

  @doc "The directory of the job called `name`."
  @spec job_dir(String.t()) :: Path.t()
  def job_dir(name), do: Path.join([root(), "jobs", name])

  @doc """
  A new path for a temp file: `<dir>/<prefix>_<random><ext>`, in the current
  job's directory when there is one, else in `root/0`. The directory exists;
  the file does not.
  """
  @spec path(String.t(), String.t()) :: Path.t()
  def path(prefix, ext \\ "") do
    dir = current() || ensure_root()
    Path.join(dir, "#{prefix}_#{token()}#{ext}")
  end

  @doc "The job directory this process writes to, or nil."
  @spec current() :: Path.t() | nil
  def current, do: Process.get(@key)

  @doc "Makes this process (a task of the job's) write into `dir` (another's `current/0`)."
  @spec adopt(Path.t() | nil) :: :ok
  def adopt(nil), do: :ok

  def adopt(dir) do
    Process.put(@key, dir)
    :ok
  end

  @doc """
  Runs `fun` with `job_dir(name)` as this process's temp directory: emptied
  first (what an earlier, killed attempt left), removed afterwards. The
  process is recorded as its owner, so neither `sweep/1` nor
  `remove_orphaned/1` removes it while it runs.

  A name another live process owns already is given a unique suffix rather
  than shared.
  """
  @spec with_job_dir(String.t(), (-> result)) :: result when result: var
  def with_job_dir(name, fun) when is_function(fun, 0) do
    name = if register(name), do: name, else: claim_unique(name)
    dir = job_dir(name)
    previous = current()

    try do
      File.rm_rf(dir)
      File.mkdir_p!(dir)
      Process.put(@key, dir)
      fun.()
    after
      if previous, do: Process.put(@key, previous), else: Process.delete(@key)
      File.rm_rf(dir)
      unregister(name)
    end
  end

  @doc """
  Removes the job directory `name` unless a live process on this node owns
  it. For code that learns a job was killed. Never raises.
  """
  @spec remove_orphaned(String.t()) :: :ok
  def remove_orphaned(name) do
    if not owned?(name), do: File.rm_rf(job_dir(name))
    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Removes what killed jobs and older releases left behind (see the moduledoc).

  Options: `:max_age` (milliseconds; default the `:temp_file_max_age` config),
  `:now` (`System.os_time(:second)`, for tests). Returns how many entries were
  removed. Never raises.
  """
  @spec sweep(keyword()) :: non_neg_integer()
  def sweep(opts \\ []) do
    max_age = Keyword.get_lazy(opts, :max_age, &max_age/0)
    now = Keyword.get_lazy(opts, :now, fn -> System.os_time(:second) end)
    cutoff = now - div(max_age, 1000)

    removed = sweep_jobs(cutoff) + sweep_root(cutoff) + sweep_legacy(cutoff)

    if removed > 0,
      do: Logger.info("Storage temp files: removed #{removed} left behind by killed jobs")

    removed
  rescue
    error ->
      Logger.warning("Storage temp files: sweep failed: #{Exception.message(error)}")
      0
  end

  @doc false
  def max_age do
    case Application.get_env(:phoenix_kit, :temp_file_max_age) do
      ms when is_integer(ms) and ms > 0 -> ms
      _ -> @default_max_age
    end
  end

  defp sweep_jobs(cutoff) do
    jobs = Path.join(root(), "jobs")

    for name <- ls(jobs),
        not owned?(name),
        newest_mtime(Path.join(jobs, name)) < cutoff,
        reduce: 0 do
      count ->
        File.rm_rf(Path.join(jobs, name))
        count + 1
    end
  end

  # Loose files, and the scratch directories some steps make (an SVG's
  # private copy, an HDR working set), outside any job.
  defp sweep_root(cutoff) do
    root = root()

    for name <- ls(root), name != "jobs", reduce: 0 do
      count -> count + remove_stale(Path.join(root, name), cutoff)
    end
  end

  defp remove_stale(path, cutoff) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} when mtime < cutoff ->
        remove(path)

      {:ok, %File.Stat{type: :directory}} ->
        if newest_mtime(path) < cutoff do
          File.rm_rf(path)
          1
        else
          0
        end

      _ ->
        0
    end
  end

  defp sweep_legacy(cutoff) do
    tmp = System.tmp_dir!()

    for name <- ls(tmp),
        Regex.match?(@legacy, name),
        path = Path.join(tmp, name),
        stale_file?(path, cutoff),
        reduce: 0 do
      count -> count + remove(path)
    end
  end

  defp remove(path) do
    case File.rm(path) do
      :ok -> 1
      {:error, _} -> 0
    end
  end

  # A regular file (never a link, never a directory) last written before `cutoff`.
  defp stale_file?(path, cutoff) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} -> mtime < cutoff
      _ -> false
    end
  end

  # The latest modification time of a directory and everything in it: a job on
  # another node sharing this temp dir keeps writing its renditions.
  defp newest_mtime(path) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{type: :directory, mtime: mtime}} ->
        path
        |> ls()
        |> Enum.map(&newest_mtime(Path.join(path, &1)))
        |> Enum.max(fn -> 0 end)
        |> max(mtime)

      {:ok, %File.Stat{mtime: mtime}} ->
        mtime

      {:error, _} ->
        0
    end
  end

  defp ls(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, _} -> []
    end
  end

  defp ensure_root do
    root = root()
    File.mkdir_p!(root)
    root
  end

  # A process on this node runs the job. Without the registry (a test that
  # starts no supervisor) nobody is known to own it, and the job's own
  # `after` still removes it.
  defp owned?(name) do
    Registry.lookup(@registry, name) != []
  rescue
    ArgumentError -> true
  end

  defp register(name) do
    case Registry.register(@registry, name, nil) do
      {:ok, _} -> true
      {:error, {:already_registered, _}} -> false
    end
  rescue
    ArgumentError -> true
  end

  defp claim_unique(name) do
    unique = "#{name}-#{token()}"
    register(unique)
    unique
  end

  defp unregister(name) do
    Registry.unregister(@registry, name)
  rescue
    ArgumentError -> :ok
  end

  defp token, do: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
end
