defmodule PhoenixKit.Install.TouchedFiles do
  @moduledoc """
  The list of project files a `mix phoenix_kit.install` / `mix phoenix_kit.update`
  run created, changed or removed, printed when it ends.

  Igniter shows its diff only when it asks for confirmation, so under `--yes`
  its edits are written without a word, and the steps that run after it (the
  CSS edit, migration files, vendored JavaScript, `.phoenix_kit.exs`) write
  outside Igniter altogether. Comparing a snapshot of the project taken before
  the run with one taken after covers both, whichever step wrote the file.

  A snapshot is a hash of each file's content (size and modification time
  for a file over 8 MB) under the folders the tasks write to: `config/`, `lib/`, `assets/` (not
  `node_modules/`), `priv/` (not `priv/static/uploads/`) and a few root files.
  A file whose bytes did not change is not listed even when it was rewritten.
  Past `@max_files` files the walk stops and no summary is printed: a project
  that large is better served by `git status`.

  `mix igniter.install phoenix_kit` never calls the task's `run/1`, so it gets
  no summary; Igniter itself shows the diff there unless `--yes` is given.
  """

  @roots ~w(config lib assets priv test/support)
  @root_files ~w(mix.exs .formatter.exs .phoenix_kit.exs .gitignore)
  @skip_dirs ~w(node_modules .git _build deps)
  # Where uploads, media and generated sitemaps live by default: written by
  # the running app (the update starts it), not by the task, and large.
  @skip_paths ~w(priv/uploads priv/media priv/static/uploads priv/static/sitemaps)
  @max_files 20_000
  @max_hashed_bytes 8_000_000

  @type fingerprint ::
          {:hash, binary()} | {:stat, non_neg_integer(), integer()} | :unreadable
  @type snapshot :: %{optional(String.t()) => fingerprint()} | :too_large

  @doc """
  Runs `fun` and prints the files it created, changed or removed under `root`.

  Returns what `fun` returns. Nested calls (the install task calls itself for
  its retry pass) print once, for the outermost call.
  """
  @spec around(String.t(), (-> result)) :: result when result: var
  def around(root \\ ".", fun) when is_function(fun, 0) do
    if Process.get(__MODULE__) do
      fun.()
    else
      Process.put(__MODULE__, true)
      before = snapshot(root)

      try do
        fun.()
      after
        Process.delete(__MODULE__)
        root |> snapshot() |> then(&diff(before, &1)) |> print()
      end
    end
  end

  @doc "A snapshot of the files under `root` that the tasks may write."
  @spec snapshot(String.t()) :: snapshot()
  def snapshot(root \\ ".") do
    files =
      Enum.flat_map(@root_files, fn name ->
        if File.regular?(Path.join(root, name)), do: [name], else: []
      end)

    @roots
    |> Enum.reduce_while({length(files), files}, fn dir, acc ->
      case walk(root, dir, acc) do
        :too_large -> {:halt, :too_large}
        acc -> {:cont, acc}
      end
    end)
    |> case do
      :too_large -> :too_large
      {_count, paths} -> Map.new(paths, &{&1, fingerprint(Path.join(root, &1))})
    end
  end

  @doc """
  `{created, changed, removed}` between two snapshots, each sorted; `:unknown`
  when either was too large to take.
  """
  @spec diff(snapshot(), snapshot()) ::
          {[String.t()], [String.t()], [String.t()]} | :unknown
  def diff(:too_large, _), do: :unknown
  def diff(_, :too_large), do: :unknown

  def diff(before, later) do
    created = later |> Map.keys() |> Enum.reject(&Map.has_key?(before, &1))
    removed = before |> Map.keys() |> Enum.reject(&Map.has_key?(later, &1))

    changed =
      for {path, print} <- later,
          Map.has_key?(before, path),
          before[path] != print,
          do: path

    {Enum.sort(created), Enum.sort(changed), Enum.sort(removed)}
  end

  @doc "The summary `around/2` prints, or `nil` when there is nothing to say."
  @spec summary({[String.t()], [String.t()], [String.t()]} | :unknown) :: String.t() | nil
  def summary(:unknown), do: nil
  def summary({[], [], []}), do: nil

  def summary({created, changed, removed}) do
    sections =
      [{"created", created}, {"changed", changed}, {"removed", removed}]
      |> Enum.reject(fn {_, paths} -> paths == [] end)
      |> Enum.map_join("\n", fn {label, paths} ->
        "  #{label}:\n" <> Enum.map_join(paths, "\n", &"    #{&1}")
      end)

    "\nFiles this run touched:\n" <> sections <> "\n"
  end

  defp print(diff) do
    case summary(diff) do
      nil -> :ok
      text -> Mix.shell().info(text)
    end
  end

  defp walk(_root, _rel, :too_large), do: :too_large

  defp walk(root, rel, acc) do
    full = Path.join(root, rel)

    cond do
      rel in @skip_paths or Path.basename(rel) in @skip_dirs ->
        acc

      File.dir?(full) and not symlink?(full) ->
        walk_dir(root, rel, full, acc)

      File.regular?(full) ->
        {count, paths} = acc
        if count >= @max_files, do: :too_large, else: {count + 1, [rel | paths]}

      true ->
        acc
    end
  end

  defp walk_dir(root, rel, full, acc) do
    case File.ls(full) do
      {:ok, names} -> Enum.reduce_while(names, acc, &walk_entry(root, rel, &1, &2))
      _ -> acc
    end
  end

  defp walk_entry(root, rel, name, acc) do
    case walk(root, Path.join(rel, name), acc) do
      :too_large -> {:halt, :too_large}
      acc -> {:cont, acc}
    end
  end

  defp symlink?(path) do
    match?({:ok, %File.Stat{type: :symlink}}, File.lstat(path))
  end

  # Content, not mtime, for the files the tasks write (all small): a step
  # that rewrites a file with the same bytes changed nothing. A large file
  # (an image or a bundle under priv/) is compared by size and mtime instead
  # of being read twice per run.
  defp fingerprint(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{size: size}} when size <= @max_hashed_bytes ->
        case File.read(path) do
          {:ok, bytes} -> {:hash, :crypto.hash(:sha256, bytes)}
          _ -> :unreadable
        end

      {:ok, %File.Stat{size: size, mtime: mtime}} ->
        {:stat, size, mtime}

      _ ->
        :unreadable
    end
  end
end
