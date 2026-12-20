defmodule PhoenixKit.ConsoleAgent.Live do
  @moduledoc """
  Live view, the site's side: one WebSocket to the console while someone there is looking
  at this site (or always, when the site admin chose "Always stay connected").

  How a socket starts:

    * **wake**: the console posts a signed `POST /phoenix_kit/console/wake` when a member
      opens this site's page (`PhoenixKitWeb.ConsoleWakeController`);
    * **fallback**: a check-in reply carries `go_live` (the console could not wake us);
    * **always connected**: a link setting, honoured at each acknowledged check-in.

  All three call `ensure_connected/2`, which is idempotent: one client process per link on
  this node (`LiveClient` under a `DynamicSupervisor`, never in an Oban job), and one socket
  per link across the site's nodes. That second rule is a row lease on the link
  (`live_lease_until`, `live_owner`, renewed every 5 s for 20 s): a client that cannot
  take it stops; each take bumps `live_fence`, which the client sends to the console, so
  the console keeps the newest socket and closes an older one.

  What travels on the socket is the site's own choice, as everywhere: the values of the
  items switched on for this link that are collected at every check-in, and the answers to
  the console's questions for reports switched on here. Nothing that is switched off.
  """

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Items, Link, LiveClient}

  # Both started by `PhoenixKit.Supervisor`.
  @registry PhoenixKit.ConsoleAgent.LiveRegistry
  @supervisor PhoenixKit.ConsoleAgent.LiveSupervisor
  @held_statuses Link.held_statuses()
  @lease_seconds 20
  @max_stream_ttl 300

  @doc "How long a lease is held without renewal, in seconds."
  @spec lease_seconds() :: pos_integer()
  def lease_seconds, do: @lease_seconds

  @doc """
  Makes sure a live client runs for `link` on this node. `stream_ttl` (seconds, capped at
  #{@max_stream_ttl}) asks it to stream values for that long; `nil` only connects (always
  connected). Returns `:ok` or `{:error, reason}`; never raises.
  """
  @spec ensure_connected(Link.t(), non_neg_integer() | nil) :: :ok | {:error, term()}
  def ensure_connected(link, stream_ttl \\ nil)

  # Held apart by the console (a copy, or back from a restore): no live view until its owner
  # decides.
  def ensure_connected(%Link{last_reply_status: held}, _ttl) when held in @held_statuses,
    do: {:error, :held}

  def ensure_connected(%Link{status: "active", uuid: uuid} = link, stream_ttl) do
    ttl = clamp_ttl(stream_ttl)

    case Registry.lookup(@registry, uuid) do
      [{pid, _}] ->
        stream(pid, ttl)

      [] ->
        start(link, ttl)
    end
  rescue
    _ -> {:error, :not_started}
  catch
    :exit, _ -> {:error, :not_started}
  end

  def ensure_connected(%Link{}, _ttl), do: {:error, :not_active}

  defp start(link, ttl) do
    client = Application.get_env(:phoenix_kit, :console_agent_live_client, LiveClient)

    case DynamicSupervisor.start_child(@supervisor, {client, link: link, stream_ttl: ttl}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, pid}} -> stream(pid, ttl)
      :ignore -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp stream(pid, ttl) do
    if ttl, do: send(pid, {:stream, ttl})
    :ok
  end

  @doc "Stops this node's live client of `link`, if any (pause, forget, setting off)."
  @spec disconnect(String.t()) :: :ok
  def disconnect(link_uuid) do
    case Registry.lookup(@registry, link_uuid) do
      [{pid, _}] -> send(pid, :stop)
      [] -> :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "Whether this node holds a live client of `link_uuid`."
  @spec running?(String.t()) :: boolean()
  def running?(link_uuid), do: Registry.lookup(@registry, link_uuid) != []

  @doc "The registry name a client registers under."
  @spec via(String.t()) :: {:via, module(), {atom(), String.t()}}
  def via(link_uuid), do: {:via, Registry, {@registry, link_uuid}}

  @doc "Whether the site admin chose to keep this link's socket open at all times."
  @spec always_connected?(Link.t()) :: boolean()
  def always_connected?(%Link{settings: settings}),
    do: Map.get(settings || %{}, "always_connected") == true

  @doc "Switches \"Always stay connected\" for a link."
  @spec set_always_connected(Link.t(), boolean()) :: {:ok, Link.t()} | {:error, term()}
  def set_always_connected(%Link{uuid: uuid}, on?) when is_boolean(on?) do
    result =
      Items.update_settings(uuid, fn settings ->
        settings
        |> Map.put("always_connected", on?)
        |> Map.delete("console_suggests_always")
      end)

    case result do
      # A running client (here or on another node) reads the setting at its next tick.
      {:ok, %Link{} = link} ->
        if on?, do: ensure_connected(link), else: disconnect(uuid)
        {:ok, link}

      other ->
        other
    end
  end

  # Disconnect only reaches this node. Use the same database condition for
  # every lease change and for data collected on a socket on another node.
  defp available(uuid) do
    from(l in Link,
      where: l.uuid == ^uuid and l.status == "active",
      where: is_nil(l.last_reply_status) or l.last_reply_status not in @held_statuses
    )
  end

  @doc false
  def available_link(uuid), do: ConsoleAgent.repo().one(available(uuid))

  @doc """
  Takes (or renews) the live lease of a link for `owner`. Returns `{:ok, fence}` with the
  fencing token of this holding, or `:taken` while another holder's lease runs.
  """
  @spec take_lease(String.t(), String.t()) :: {:ok, integer()} | :taken
  def take_lease(link_uuid, owner) do
    now = ConsoleAgent.now()
    until = DateTime.add(now, @lease_seconds)

    {count, rows} =
      ConsoleAgent.repo().update_all(
        from(l in available(link_uuid),
          where: is_nil(l.live_lease_until) or l.live_lease_until < ^now,
          select: l.live_fence
        ),
        set: [live_lease_until: until, live_owner: owner],
        inc: [live_fence: 1]
      )

    if count == 1, do: {:ok, hd(rows)}, else: :taken
  end

  @doc "Renews a lease held by `owner` under `fence`; `:lost` if it is no longer theirs."
  @spec renew_lease(String.t(), String.t(), integer()) :: :ok | :lost
  def renew_lease(link_uuid, owner, fence) do
    until = DateTime.add(ConsoleAgent.now(), @lease_seconds)

    {count, _} =
      ConsoleAgent.repo().update_all(
        from(l in available(link_uuid),
          where: l.live_owner == ^owner and l.live_fence == ^fence
        ),
        set: [live_lease_until: until]
      )

    if count == 1, do: :ok, else: :lost
  end

  @doc """
  A new fence for the holder's next connection attempt (a reconnect): `{:ok, fence}`, or
  `:lost` when the lease is no longer theirs.
  """
  @spec bump_fence(String.t(), String.t(), integer()) :: {:ok, integer()} | :lost
  def bump_fence(link_uuid, owner, fence) do
    until = DateTime.add(ConsoleAgent.now(), @lease_seconds)

    {count, rows} =
      ConsoleAgent.repo().update_all(
        from(l in available(link_uuid),
          where: l.live_owner == ^owner and l.live_fence == ^fence,
          select: l.live_fence
        ),
        set: [live_lease_until: until],
        inc: [live_fence: 1]
      )

    if count == 1, do: {:ok, hd(rows)}, else: :lost
  end

  @doc "Gives a lease back (a clean stop), so another node may take it at once."
  @spec release_lease(String.t(), String.t(), integer()) :: :ok
  def release_lease(link_uuid, owner, fence) do
    ConsoleAgent.repo().update_all(
      from(l in Link,
        where: l.uuid == ^link_uuid and l.live_owner == ^owner and l.live_fence == ^fence
      ),
      set: [live_lease_until: nil, live_owner: nil]
    )

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  The values a live socket sends: the items switched on for `link` that are collected at
  every check-in, encoded as in a check-in (`%{key => encoded}`).
  """
  @spec values(Link.t()) :: map()
  def values(%Link{} = link) do
    enabled = Items.enabled_keys(link)

    Items.declared()
    |> Enum.filter(&(&1.key in enabled and &1.every == :check_in and &1.kind != :report))
    |> Items.collect_all()
    |> Map.new()
  end

  defp clamp_ttl(ttl) when is_integer(ttl) and ttl > 0, do: min(ttl, @max_stream_ttl)
  defp clamp_ttl(_ttl), do: nil
end
