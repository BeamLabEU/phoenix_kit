defmodule PhoenixKit.ObanCrons do
  @moduledoc """
  The Oban cron jobs installed modules declare, so a host does not have to copy them into
  its config by hand.

  A module declares its scheduled workers with the optional `c:PhoenixKit.Module.oban_crons/0`
  callback, next to `c:PhoenixKit.Module.oban_queues/0`:

      @impl PhoenixKit.Module
      def oban_crons, do: [{"0 3 * * *", MyModule.Workers.NightlyRebuild}]

  `mix phoenix_kit.install` writes every declared entry into the new crontab and
  `mix phoenix_kit.update` adds the ones an existing crontab is missing
  (`PhoenixKit.Install.ObanConfig.ensure_module_cron_entries/4`). The host's say wins, as
  it does for core's own workers: a schedule the host wrote is never changed, and an entry
  the host commented out of its crontab is a declined entry that is not offered again.

  Entries are read from **every installed module**, enabled or not, and a module is found
  without the registry when the installer runs before it exists (the same rule as
  `PhoenixKit.ObanQueues`). A worker should do nothing while its module is switched off.

  ## Entries of a switched-off module

  They are written all the same, so that enabling the module later finds its entry in
  place. So that a host can tell why the job is there, an entry written while its module
  is switched off gets a comment line above it that names the worker (one line):

      # MyModule.Workers.NightlyRebuild: My module was off when this was added: the job is expected to do nothing until it is enabled
      {"0 6 * * *", MyModule.Workers.NightlyRebuild}

  and the task output names it. The entry stays active; commenting the entry's line out
  declines it, like any other entry. The comment records the state at the time of the
  run: it is not rewritten when the module is enabled later, and an entry already in the
  crontab never gets one. "Expected to", because only the worker's own check of its
  module makes it do nothing.

  Deleting an entry by hand leaves its comment behind; the next update, adding the entry
  again, replaces it. A comment as the updater wrote it does not decline the entry. One
  the host has edited is an ordinary comment again: left behind after deleting its entry,
  it names the worker and so reads as declining it, which the update's output says.

  "Switched off" is the module's own `c:PhoenixKit.Module.enabled?/0` answering `false`
  (`switched_off/2`); a worker several modules declare is marked only when all of them
  are off. When the state cannot be told — no running repo or no readable settings table
  (a first install, the update's configuration-only pass, a release whose settings
  columns are not migrated yet), or an `enabled?/0` that raises, exits, takes too long or
  is missing — nothing is marked.

  ## One entry per worker

  The installer decides whether an entry is already there by the worker's name, so a worker
  has one schedule and no `args`. If two modules declare the same worker with different
  schedules, the first (modules sorted by name) wins and the other is reported as a
  conflict.

  ## What is dropped

  An entry is ignored, with a warning, when the cron expression is not one Oban's own
  parser accepts (`Oban.Cron.parse/1`, or `Oban.Plugins.Cron.parse/1` before Oban 2.24
  renamed the plugin) or the worker is not a loaded Elixir module exporting `perform/1`.
  That is deliberate:
  Oban refuses to start when its crontab names something that is not a worker, so one bad
  declaration must not reach the host's config.
  """

  require Logger

  alias PhoenixKit.Cache
  alias PhoenixKit.ObanQueues
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Queries, as: SettingsQueries

  # Read only to find out whether the settings table answers; no such row exists.
  @probe_key "oban_crons_state_probe"

  # How long one module may take to answer, how long all of them together may (the
  # time `update_mode` stays lifted), and how long a name may be in a comment.
  @ask_timeout 5_000
  @ask_total 30_000
  @max_label 80

  @typedoc "One cron entry: the schedule and the worker."
  @type entry :: {String.t(), module()}

  @typedoc "Two modules declaring one worker with different schedules."
  @type conflict :: %{
          worker: module(),
          kept: entry(),
          kept_owner: module(),
          ignored: entry(),
          ignored_owner: module()
        }

  @doc """
  The cron entries to configure, one per worker, and the conflicts found on the way.

  `modules` defaults to the registered modules when the registry is running and to a
  `.beam` scan otherwise (the install and update tasks run before the registry exists).
  """
  @spec declared([module()] | nil) :: {[entry()], [conflict()]}
  def declared(modules \\ nil) do
    {entries, conflicts, _owners} = declared_with_owners(modules)
    {entries, conflicts}
  end

  @doc """
  `declared/1`, plus every module that declares each worker (a shared or conflicting
  declaration has several), asking each module once.
  """
  @spec declared_with_owners([module()] | nil) ::
          {[entry()], [conflict()], %{module() => [module()]}}
  def declared_with_owners(modules \\ nil) do
    owned =
      (modules || ObanQueues.installed_modules())
      |> Enum.uniq()
      |> Enum.sort_by(&inspect/1)
      |> Enum.flat_map(&module_crons/1)

    {entries, conflicts} = merge(owned)

    owners =
      owned
      |> Enum.group_by(fn {_owner, {_cron, worker}} -> worker end, &elem(&1, 0))
      |> Map.new(fn {worker, modules} -> {worker, Enum.uniq(modules)} end)

    {entries, conflicts, owners}
  end

  @doc """
  The workers whose declaring modules are all switched off, each with those modules'
  names (`c:PhoenixKit.Module.module_name/0`, kept to one line without braces, at most
  80 characters).

  `owners` is the map `declared_with_owners/1` returns. A module is off only when its
  `enabled?/0` answers `false`. When settings cannot be read the result is empty and no
  module is asked: a module's `enabled?/0` answers `false` for "unreadable" too. For
  the same reason every `false` is confirmed by reading the settings table once more
  right after it: when that read fails (a connection lost since the first one), nothing
  is marked at all, because the answer may have been "unreadable".

  Each module is asked in a process of its own, not linked to the caller, so one that
  crashes (a linked child of its own included) or does not answer in time is simply not
  known to be off.

  Under `update_mode` (`mix phoenix_kit.update`) every settings read answers "not set",
  so the flag is lifted while the modules are asked and put back by the caller. It is
  application env of the Mix task's own VM; a running server is another one.

  Options: `:timeout` in milliseconds (5000), per module and per question, the modules
  being asked one after another; `:total_timeout` (30000), for all the modules' answers
  together: one not asked before it is over is not known to be off; `:read`, a seam for tests, which
  replaces the reading — a function given the question (a zero-arity function) that
  returns its answer, or `:unreadable` without asking; `:confirm`, the read that follows
  a `false` (a zero-arity function that raises or exits when settings cannot be read),
  which defaults to nothing when `:read` is given.
  """
  @spec switched_off(%{module() => [module()]}, keyword()) :: %{module() => [String.t()]}
  def switched_off(owners, opts \\ [])

  def switched_off(owners, _opts) when map_size(owners) == 0, do: %{}

  def switched_off(owners, opts) do
    read = Keyword.get(opts, :read, &read_settings/1)
    timeout = Keyword.get(opts, :timeout, @ask_timeout)

    confirm =
      Keyword.get_lazy(opts, :confirm, fn ->
        if Keyword.has_key?(opts, :read), do: fn -> :ok end, else: &probe/0
      end)

    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :total_timeout, @ask_total)

    case read.(fn -> switched_off_workers(owners, {timeout, deadline}, confirm) end) do
      :unreadable ->
        %{}

      workers ->
        labels =
          workers
          |> Enum.flat_map(&Map.fetch!(owners, &1))
          |> Enum.uniq()
          |> Map.new(&{&1, label(&1, remaining(timeout, deadline))})

        Map.new(workers, fn worker ->
          {worker, Enum.map(owners[worker], &Map.fetch!(labels, &1))}
        end)
    end
  rescue
    error -> none_known_off(Exception.message(error))
  catch
    kind, reason -> none_known_off({kind, reason})
  end

  @doc "A one-line description of a conflict, for the installer's output."
  @spec describe_conflict(conflict()) :: String.t()
  def describe_conflict(
        %{worker: worker, kept: {kept_cron, _}, ignored: {ignored_cron, _}} = conflict
      ) do
    "Oban cron: #{inspect(worker)} is declared by #{inspect(conflict.kept_owner)} at " <>
      "#{inspect(kept_cron)} and by #{inspect(conflict.ignored_owner)} at " <>
      "#{inspect(ignored_cron)}; keeping #{inspect(kept_cron)}"
  end

  defp none_known_off(reason) do
    Logger.debug("[PhoenixKit] cannot tell which modules are off: #{inspect(reason)}")
    %{}
  end

  # The workers all of whose modules are off, asking each module once. A module gets
  # `timeout` or what is left of `total`, whichever is less; with nothing left it is not
  # asked, so `update_mode` is never lifted for longer than `total`.
  defp switched_off_workers(owners, {timeout, deadline}, confirm) do
    off =
      owners
      |> Map.values()
      |> Enum.concat()
      |> Enum.uniq()
      |> Enum.filter(fn module ->
        left = remaining(timeout, deadline)
        left > 0 and off?(module, left) and confirm_read!(confirm, remaining(timeout, deadline))
      end)
      |> MapSet.new()

    for {worker, [_ | _] = modules} <- owners,
        Enum.all?(modules, &MapSet.member?(off, &1)),
        do: worker
  end

  # A module's `enabled?/0` answers `false` when its settings read failed too (the
  # modules and `Settings` both rescue into the default), so a `false` counts only when
  # the settings table still answers right after it. `confirm` raises or exits when it
  # does not, which ends the whole question in `switched_off/2`: nothing is marked.
  defp confirm_read!(_confirm, 0), do: throw(:confirmation_timeout)

  defp confirm_read!(confirm, timeout) do
    case isolated(confirm, timeout) do
      {:ok, _answer} -> true
      {:error, reason} -> throw({:confirmation_failed, reason})
    end
  end

  defp remaining(timeout, deadline),
    do: min(timeout, max(0, deadline - System.monotonic_time(:millisecond)))

  defp off?(module, timeout) do
    question = fn ->
      Code.ensure_loaded?(module) and function_exported?(module, :enabled?, 0) and
        module.enabled?() == false
    end

    case isolated(question, timeout) do
      {:ok, off} ->
        off

      {:error, reason} ->
        Logger.debug(
          "[PhoenixKit] cannot tell whether #{inspect(module)} is off: #{inspect(reason)}"
        )

        false
    end
  end

  defp label(_module, 0), do: "The module"

  defp label(module, timeout) do
    case isolated(fn -> comment_safe(module.module_name()) end, timeout) do
      {:ok, name} when name != "" ->
        name

      other ->
        Logger.debug("[PhoenixKit] no usable name for #{inspect(module)}: #{inspect(other)}")
        "The module"
    end
  end

  # The name goes into a comment in the host's config, so it must not be able to leave
  # it (line breaks and other control or separator characters become one space) nor look
  # like the start of an entry (braces do too).
  defp comment_safe(name) do
    name = name |> String.replace(~r/[\s\p{C}\p{Z}{}]+/u, " ") |> String.trim()

    if String.length(name) > @max_label,
      do: String.slice(name, 0, @max_label - 3) <> "...",
      else: name
  end

  # Runs `fun` in a process of its own, so that nothing it does reaches the caller, which
  # has `update_mode` to put back — an exit signal from a linked child that crashed
  # included, which no `rescue` or `catch` sees. It counts as the caller's callee
  # (`$callers`), so what the caller may use (a sandbox connection) it may use too.
  defp isolated(fun, timeout) do
    caller = self()
    callers = [caller | Process.get(:"$callers", [])]
    tag = make_ref()

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.put(:"$callers", callers)
        send(caller, {tag, outcome(fun)})
      end)

    receive do
      {^tag, outcome} ->
        Process.demonitor(monitor, [:flush])
        outcome

      {:DOWN, ^monitor, :process, ^pid, reason} ->
        {:error, reason}
    after
      timeout ->
        stop(pid, monitor, tag)
        {:error, :timeout}
    end
  end

  # Returns once the process is gone, with nothing of it left in the mailbox: an answer
  # sent just before the kill arrives ahead of the `:DOWN`.
  defp stop(pid, monitor, tag) do
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _reason} -> :ok
    end

    receive do
      {^tag, _late} -> :ok
    after
      0 -> :ok
    end
  end

  defp outcome(fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, Exception.message(error)}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp read_settings(ask) do
    if Settings.repo_available?() do
      probe()
      with_settings_reads(ask)
    else
      :unreadable
    end
  end

  # Raises or exits when there is no database or no settings table. A direct row read,
  # which `update_mode` does not touch.
  defp probe do
    _ = SettingsQueries.get_setting_by_key(@probe_key)
    :ok
  end

  # The one place `update_mode` is lifted. `ask` runs the modules' code in processes of
  # their own (`isolated/2`), so this one lives to put the flag back. That comes first;
  # clearing the settings cache then keeps what was just read from being served to this
  # process for the rest of the run, which expects settings to read as unset. The clear
  # is a cast: another process may still be served a value for an instant.
  defp with_settings_reads(ask) do
    case Application.get_env(:phoenix_kit, :update_mode, false) do
      off when off in [nil, false] ->
        ask.()

      mode ->
        Application.put_env(:phoenix_kit, :update_mode, false)

        try do
          ask.()
        after
          Application.put_env(:phoenix_kit, :update_mode, mode)
          Cache.clear(:settings)
        end
    end
  end

  defp module_crons(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :oban_crons, 0) do
      module.oban_crons() |> normalize(module)
    else
      []
    end
  rescue
    error ->
      Logger.warning(
        "[PhoenixKit] #{inspect(module)}.oban_crons/0 failed: #{Exception.message(error)}"
      )

      []
  end

  # Accepts `[{cron, worker}]`; drops (with a warning) anything else, so one malformed
  # declaration cannot take the installer down or reach a host's config.
  defp normalize(declared, owner) when is_list(declared) do
    Enum.flat_map(declared, fn entry ->
      case normalize_entry(entry) do
        {:ok, normalized} ->
          [{owner, normalized}]

        :error ->
          Logger.warning(
            "[PhoenixKit] ignoring invalid Oban cron declaration #{inspect(entry)} from " <>
              "#{inspect(owner)}: expected {cron, worker}, a cron expression Oban accepts and " <>
              "a loaded worker module"
          )

          []
      end
    end)
  end

  defp normalize(declared, owner) do
    Logger.warning(
      "[PhoenixKit] #{inspect(owner)} declared Oban crons as #{inspect(declared)}; " <>
        "expected a list of {cron, worker}"
    )

    []
  end

  defp normalize_entry({cron, worker}) when is_binary(cron) and is_atom(worker) do
    cron = cron |> String.split() |> Enum.join(" ")

    if valid_cron?(cron) and worker?(worker), do: {:ok, {cron, worker}}, else: :error
  end

  defp normalize_entry(_entry), do: :error

  defp valid_cron?(cron) do
    case parser() do
      nil ->
        Logger.warning(
          "[PhoenixKit] cannot validate Oban cron expressions: this Oban version has no " <>
            "Oban.Cron.parse/1 or Oban.Plugins.Cron.parse/1"
        )

        false

      parser ->
        match?({:ok, _}, parser.parse(cron))
    end
  rescue
    _ in [ArgumentError, FunctionClauseError] -> false
  end

  # Oban 2.24 moved the public parser from `Oban.Plugins.Cron` to `Oban.Cron`; `mix.exs`
  # allows both. A dynamic call keeps the version that is not installed out of the compile.
  defp parser do
    Enum.find([Oban.Cron, Oban.Plugins.Cron], fn module ->
      Code.ensure_loaded?(module) and function_exported?(module, :parse, 1)
    end)
  end

  # An Elixir module (`Elixir.` alias): the installer writes the worker with `inspect/1`
  # and looks it up by `Module.concat/1`, which an Erlang-style atom would not survive.
  defp worker?(worker) do
    elixir_module?(worker) and Code.ensure_loaded?(worker) and
      function_exported?(worker, :perform, 1)
  end

  defp elixir_module?(module), do: match?("Elixir." <> _, Atom.to_string(module))

  # First declaration of a worker wins; the same entry again is a shared declaration, a
  # different schedule is a conflict.
  defp merge(owned_entries) do
    {kept, conflicts} =
      Enum.reduce(owned_entries, {%{}, []}, fn {owner, {_cron, worker} = entry},
                                               {kept, conflicts} ->
        case Map.fetch(kept, worker) do
          :error ->
            {Map.put(kept, worker, {owner, entry}), conflicts}

          {:ok, {_owner, ^entry}} ->
            {kept, conflicts}

          {:ok, {kept_owner, kept_entry}} ->
            conflict = %{
              worker: worker,
              kept: kept_entry,
              kept_owner: kept_owner,
              ignored: entry,
              ignored_owner: owner
            }

            {kept, [conflict | conflicts]}
        end
      end)

    ordered =
      owned_entries
      |> Enum.map(fn {_owner, {_cron, worker}} -> worker end)
      |> Enum.uniq()
      |> Enum.map(fn worker -> kept |> Map.fetch!(worker) |> elem(1) end)

    {ordered, Enum.reverse(conflicts)}
  end
end
