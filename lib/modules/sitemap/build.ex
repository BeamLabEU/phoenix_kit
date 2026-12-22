defmodule PhoenixKit.Modules.Sitemap.Build do
  @moduledoc """
  One run of the generator: where its files go, and what went wrong.

  The generator writes every file through `put/5`. A build started with `start/0`
  writes into a new generation in the database (`PhoenixKit.Modules.Sitemap.Store`);
  one started with `memory/0` keeps the files in memory, for tests and for a
  `Generator.generate_module/2` call that does not publish anything.

  A source that raises, a stream that fails part-way, or a language whose collection
  exits is reported with `record_failure/3`. The build is then not published: the
  previous generation keeps being served. The state lives in an Agent because the
  multilingual collection runs in other processes.
  """

  alias PhoenixKit.Modules.Sitemap.Store

  @enforce_keys [:agent, :generation]
  defstruct [:agent, :generation]

  @type t :: %__MODULE__{agent: pid(), generation: Ecto.UUID.t() | :memory}

  @doc "Starts a build that writes into a new generation in the database."
  @spec start() :: {:ok, t()} | {:error, term()}
  def start do
    with {:ok, generation} <- Store.start_generation() do
      {:ok, new(generation)}
    end
  end

  @doc "A build that keeps its files in memory and publishes nothing."
  @spec memory() :: t()
  def memory, do: new(:memory)

  defp new(generation) do
    {:ok, agent} = Agent.start_link(fn -> %{files: [], failures: [], contents: %{}} end)
    %__MODULE__{agent: agent, generation: generation}
  end

  @doc "Stops the build's Agent."
  @spec stop(t()) :: :ok
  def stop(%__MODULE__{agent: agent}) do
    if Process.alive?(agent), do: Agent.stop(agent)
    :ok
  catch
    :exit, _ -> :ok
  end

  @doc """
  Writes one file. `host` is `""` for the default set; `name` is the served path
  (`sitemap.xml`, `sitemaps/<file>.xml`, `sitemap-<style>.html`).
  """
  @spec put(t(), String.t(), String.t(), iodata(), non_neg_integer()) :: :ok
  def put(%__MODULE__{generation: :memory, agent: agent}, host, name, content, url_count) do
    content = IO.iodata_to_binary(content)

    meta = %{
      host: host,
      name: name,
      content_hash: Store.content_hash(content),
      byte_size: byte_size(content),
      url_count: url_count
    }

    Agent.update(agent, fn state ->
      %{
        state
        | files: [meta | Enum.reject(state.files, &same_file?(&1, meta))],
          contents: Map.put(state.contents, {host, name}, content)
      }
    end)
  end

  def put(%__MODULE__{generation: generation, agent: agent}, host, name, content, url_count) do
    content = IO.iodata_to_binary(content)

    {:ok, meta} =
      outside_transaction(fn -> Store.put_file(generation, host, name, content, url_count) end)

    Agent.update(agent, fn state ->
      %{state | files: [meta | Enum.reject(state.files, &same_file?(&1, meta))]}
    end)
  end

  defp same_file?(a, b), do: a.host == b.host and a.name == b.name

  # A streaming source is read inside a transaction (`Repo.stream/2` needs
  # one), which can last minutes. A file written from inside it would hold its
  # blob row locked, uncommitted, until the whole source is read, and two
  # overlapping builds writing the same content could wait on each other. So
  # the write runs in its own process, on its own connection, and commits at
  # once. Under the test sandbox there is one connection per test, so the
  # write stays in the caller there.
  defp outside_transaction(fun) do
    if Store.sandboxed?(), do: fun.(), else: in_own_process(fun)
  end

  defp in_own_process(fun) do
    callers = [self() | Process.get(:"$callers", [])]

    {_pid, ref} =
      spawn_monitor(fn ->
        Process.put(:"$callers", callers)

        result =
          try do
            {:ok, fun.()}
          rescue
            error -> {:raise, error, __STACKTRACE__}
          catch
            :exit, reason -> {:exit, reason}
          end

        exit({:shutdown, {:put_result, result}})
      end)

    receive do
      {:DOWN, ^ref, :process, _, {:shutdown, {:put_result, {:ok, value}}}} -> value
      {:DOWN, ^ref, :process, _, {:shutdown, {:put_result, {:raise, e, st}}}} -> reraise e, st
      {:DOWN, ^ref, :process, _, {:shutdown, {:put_result, {:exit, reason}}}} -> exit(reason)
      {:DOWN, ^ref, :process, _, reason} -> exit(reason)
    end
  end

  @doc "Records that `source` failed in this build, with why."
  @spec record_failure(t() | nil, term(), term()) :: :ok
  def record_failure(nil, _source, _reason), do: :ok

  def record_failure(%__MODULE__{agent: agent}, source, reason) do
    Agent.update(agent, fn state ->
      %{state | failures: state.failures ++ [{source, reason}]}
    end)
  catch
    :exit, _ -> :ok
  end

  @doc "The sources that failed, in order: `[{source, reason}]`."
  @spec failures(t()) :: [{term(), term()}]
  def failures(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.failures)

  @doc "The metadata of every file written, in the order written."
  @spec files(t()) :: [Store.meta()]
  def files(%__MODULE__{agent: agent}), do: agent |> Agent.get(& &1.files) |> Enum.reverse()

  @doc "The content of a file of a `memory/0` build."
  @spec content(t(), String.t(), String.t()) :: {:ok, binary()} | :error
  def content(%__MODULE__{agent: agent}, host \\ Store.default_host(), name) do
    Agent.get(agent, &Map.fetch(&1.contents, {host, name}))
  end

  @doc "Whether `name` was written for `host`."
  @spec written?(t(), String.t(), String.t()) :: boolean()
  def written?(%__MODULE__{} = build, host \\ Store.default_host(), name) do
    Enum.any?(files(build), &(&1.host == host and &1.name == name))
  end

  @doc "The opts entry a source's failure callback is passed under."
  @spec failure_callback(t()) :: (term(), term() -> :ok)
  def failure_callback(%__MODULE__{} = build), do: &record_failure(build, &1, &2)
end
