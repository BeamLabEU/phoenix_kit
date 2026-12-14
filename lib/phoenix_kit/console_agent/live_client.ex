defmodule PhoenixKit.ConsoleAgent.LiveClient do
  @moduledoc """
  One live socket from this site to its console (see `PhoenixKit.ConsoleAgent.Live`).

  * Before connecting it takes the link's live lease; without it the process ends
    (`:ignore`): another node of the site already holds the socket.
  * The upgrade request is signed like every other request (`Envelope`, type `"live"`,
    `GET /console/api/v1/live?fence=N`, the signed body being `"fence=N"`), over TLS with
    the peer verified.
  * The console says when to send: `{"type":"stream","ttl":s}` (someone is looking; send
    for `s` seconds) and `{"type":"idle"}`. While streaming the client sends
    `{"type":"values","values":{…}}` every 5 s, collected in a task so a slow item
    never holds the socket.
  * Every connection attempt, the first and each reconnect, takes a new fence and a fresh
    signature (a nonce is single use on the console), so a reconnect is never refused as a
    replay and the console can tell an old socket from a new one.
  * `stream` frames set a deadline (at most 300 s) but never collect more often than every
    5 s; values are filtered again, after collection, by what is switched on at that moment.
  * `{"type":"query","id":id,"key":key,"params":{…}}` asks a `:report` item a question
    (`Items.answer/3`: only an item switched on here, at most 15 s, at most 200 KB). It is
    answered in a task, `{"type":"answer","id":id,"data":{…}}` or `"error":reason`, two at
    most at a time (a third is answered `"busy"`).
  * When nothing else went out for 20 s it sends a ping, so the console knows an idle
    socket is alive (and its 60 s timeout does not close it).
  * Each tick re-reads the link: "Always stay connected" switched on or off on any node
    of the site takes effect within 5 s.
  * A collection that crashes sends nothing; one that hangs is given up after 30 s.
  * It renews the lease every 5 s and closes the socket when it loses it. Without
    "Always stay connected" it disconnects a minute after the last stream ends, and it
    does not reconnect unless a stream is still wanted.
  """

  use WebSockex

  require Logger

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Crypto, Envelope, Items, Link, Live}

  @tick_ms 5_000
  @max_stream_ttl 300
  @ping_ms 20_000
  @idle_grace_seconds 60
  @max_frame_bytes 256 * 1024
  @path "/console/api/v1/live"

  @doc false
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :link).uuid},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  @doc false
  def start_link(opts) do
    %Link{} = link = Keyword.fetch!(opts, :link)
    owner = "#{node()}/#{System.unique_integer([:positive])}"

    with {:ok, fence} <- Live.take_lease(link.uuid, owner),
         {:ok, private} <- private_key(link),
         {:ok, public} <- Crypto.decode(link.public_key) do
      state = %{
        link_uuid: link.uuid,
        owner: owner,
        fence: fence,
        stream_until: until(Keyword.get(opts, :stream_ttl)),
        idle_since: now(),
        always?: Live.always_connected?(link),
        collecting?: false,
        last_collect: nil,
        last_sent: System.monotonic_time(:millisecond),
        ticking?: false,
        reconnects: 0,
        queries: 0,
        pending: %{}
      }

      {url, conn_opts} = conn_options(link, fence, public, private)

      case WebSockex.start_link(
             url,
             __MODULE__,
             state,
             [name: Live.via(link.uuid), async: true, handle_initial_conn_failure: true] ++
               conn_opts
           ) do
        {:ok, pid} ->
          {:ok, pid}

        {:error, reason} ->
          Live.release_lease(link.uuid, owner, fence)
          {:error, reason}
      end
    else
      :taken -> :ignore
      {:error, reason} -> {:error, reason}
      :error -> {:error, :bad_key}
    end
  end

  # The options of one connection attempt: URL, signed headers, TLS.
  defp conn_options(link, fence, public, private) do
    {url, headers} = request(link, fence, public, private)

    {url,
     [
       extra_headers: headers,
       ssl_options: ssl_options(url),
       socket_connect_timeout: 5_000,
       socket_recv_timeout: 10_000
     ]}
  end

  # A new connection for a reconnect: a new fence and a fresh signature.
  defp fresh_conn(state) do
    with %Link{status: "active"} = link <- ConsoleAgent.get_link(state.link_uuid),
         {:ok, fence} <- Live.bump_fence(state.link_uuid, state.owner, state.fence),
         {:ok, private} <- private_key(link),
         {:ok, public} <- Crypto.decode(link.public_key) do
      {url, opts} = conn_options(link, fence, public, private)
      {:ok, WebSockex.Conn.new(url, opts), %{state | fence: fence}}
    else
      _ -> :error
    end
  end

  # The upgrade request: its URL and signed headers.
  defp request(link, fence, public, private) do
    base =
      case link.console_url do
        "https://" <> rest -> "wss://" <> rest
        # A development console on localhost (the only plain-http console a link accepts).
        "http://" <> rest -> "ws://" <> rest
      end

    url = base <> @path <> "?fence=#{fence}"

    headers =
      Envelope.sign_headers(
        type: "live",
        method: "GET",
        url: link.console_url <> @path,
        link_id: link.console_link_id,
        public_key: public,
        private_key: private,
        body: "fence=#{fence}"
      )
      |> Enum.reject(fn {name, _} -> name == "content-type" end)

    {url, headers}
  end

  defp private_key(link) do
    case ConsoleAgent.private_key(link) do
      {:ok, key} -> {:ok, key}
      _ -> {:error, :key_unreadable}
    end
  end

  defp ssl_options(url) do
    host = URI.parse(url).host |> to_charlist()

    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: host,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      depth: 4
    ] ++ Application.get_env(:phoenix_kit, :console_agent_live_ssl_options, [])
  end

  @impl true
  def handle_connect(_conn, state) do
    unless state.ticking?, do: schedule_tick()
    {:ok, %{state | reconnects: 0, ticking?: true}}
  end

  @impl true
  def handle_frame({:text, raw}, state) when byte_size(raw) <= @max_frame_bytes do
    case Jason.decode(raw) do
      {:ok, %{"type" => "stream", "ttl" => ttl}} when is_integer(ttl) and ttl > 0 ->
        start_streaming(%{state | stream_until: until(min(ttl, @max_stream_ttl))})

      {:ok, %{"type" => "idle"}} ->
        {:ok, %{state | stream_until: nil, idle_since: now()}}

      {:ok, %{"type" => "query", "id" => id, "key" => key} = query}
      when is_binary(id) and byte_size(id) <= 64 and is_binary(key) ->
        start_query(state, id, key, Map.get(query, "params") || %{})

      _ ->
        {:ok, state}
    end
  end

  def handle_frame(_frame, state), do: {:ok, state}

  @impl true
  def handle_info({:stream, ttl}, state),
    do: start_streaming(%{state | stream_until: until(min(ttl, @max_stream_ttl))})

  def handle_info(:tick, state) do
    schedule_tick()

    with :ok <- Live.renew_lease(state.link_uuid, state.owner, state.fence),
         %Link{status: "active"} = link <- ConsoleAgent.get_link(state.link_uuid),
         state = %{state | always?: Live.always_connected?(link)} |> unstick(),
         false <- done?(state) do
      state |> maybe_collect() |> maybe_ping()
    else
      :lost -> {:close, {4001, "lease lost"}, %{state | always?: false, stream_until: nil}}
      _ -> {:close, %{state | always?: false, stream_until: nil}}
    end
  rescue
    # A database hiccup: try again at the next tick (the lease outlives one).
    _ -> {:ok, state}
  end

  # Only the current collection's answer: one given up as hung (and killed) may still land.
  def handle_info({:values, pid, values}, %{collector: pid} = state) do
    state = %{state | collecting?: false} |> Map.put(:collector, nil)

    if streaming?(state) and values != %{} do
      message = Jason.encode!(%{"type" => "values", "values" => values})
      {:reply, {:text, message}, %{state | last_sent: System.monotonic_time(:millisecond)}}
    else
      {:ok, state}
    end
  end

  def handle_info({:answer, id, result}, state) do
    pending = Map.reject(state[:pending] || %{}, fn {_ref, pid_id} -> pid_id == id end)

    # Not idle_since: answering questions doesn't keep a socket open that nobody watches.
    state = %{state | queries: map_size(pending)} |> Map.put(:pending, pending)

    message =
      case result do
        {:ok, data} -> %{"type" => "answer", "id" => id, "data" => data}
        {:error, reason} -> %{"type" => "answer", "id" => id, "error" => to_string(reason)}
      end

    {:reply, {:text, Jason.encode!(message)},
     %{state | last_sent: System.monotonic_time(:millisecond)}}
  end

  # A question's process ended: normally after answering (already forgotten); otherwise it
  # died first, and the console is told it failed.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state[:pending] || %{}, ref) do
      {nil, _pending} ->
        {:ok, state}

      {id, pending} ->
        message = %{"type" => "answer", "id" => id, "error" => "failed"}
        state = %{state | queries: map_size(pending)} |> Map.put(:pending, pending)
        {:reply, {:text, Jason.encode!(message)}, state}
    end
  end

  def handle_info({:values, _pid, _values}, state), do: {:ok, state}

  def handle_info(:stop, state), do: {:close, %{state | always?: false, stream_until: nil}}

  def handle_info(_msg, state), do: {:ok, state}

  @impl true
  def handle_disconnect(%{reason: reason}, state) do
    attempts = state.reconnects + 1

    cond do
      remote_refused?(reason) ->
        {:ok, state}

      (state.always? or streaming?(state)) and attempts <= 5 ->
        # Short enough that the 20 s lease survives the wait (the reconnect renews it).
        Process.sleep(min(1_000 * attempts * attempts, 10_000))
        reconnect(%{state | reconnects: attempts})

      true ->
        {:ok, state}
    end
  end

  @impl true
  def terminate(_reason, state) do
    if is_pid(state[:collector]), do: Process.exit(state[:collector], :kill)
    Live.release_lease(state.link_uuid, state.owner, state.fence)
    :ok
  end

  defp reconnect(state) do
    case fresh_conn(state) do
      {:ok, conn, state} -> {:reconnect, conn, state}
      :error -> {:ok, state}
    end
  end

  # A close code in 4000-4099 is the console saying "don't come back" (superseded,
  # unknown link, revoked).
  defp remote_refused?({:remote, code, _}) when is_integer(code) and code in 4000..4099,
    do: true

  defp remote_refused?(_reason), do: false

  @max_queries 2

  # A question for a report: answered in a task (`{:answer, id, result}`), two at a time.
  defp start_query(%{queries: n} = state, id, _key, _params) when n >= @max_queries do
    message = %{"type" => "answer", "id" => id, "error" => "busy"}
    {:reply, {:text, Jason.encode!(message)}, state}
  end

  # An id already being answered is refused, so ids can't be reused to get past the limit.
  # Monitored, so one that dies without answering still frees its place (`:DOWN`).
  defp start_query(state, id, key, params) when is_map(params) do
    if id in Map.values(state[:pending] || %{}) do
      message = %{"type" => "answer", "id" => id, "error" => "busy"}
      {:reply, {:text, Jason.encode!(message)}, state}
    else
      run_query(state, id, key, params)
    end
  end

  defp start_query(state, id, _key, _params) do
    message = %{"type" => "answer", "id" => id, "error" => "invalid"}
    {:reply, {:text, Jason.encode!(message)}, state}
  end

  defp run_query(state, id, key, params) do
    parent = self()
    uuid = state.link_uuid

    {_pid, ref} =
      spawn_monitor(fn ->
        result =
          try do
            with %Link{status: "active"} = link <- ConsoleAgent.get_link(uuid),
                 {:ok, _} = answer <- Items.answer(link, key, params),
                 # Still shared once it ran: switched off meanwhile, the answer stays here.
                 %Link{status: "active"} = now <- ConsoleAgent.get_link(uuid),
                 true <- key in Items.enabled_keys(now) do
              answer
            else
              {:error, _} = error -> error
              _ -> {:error, :not_shared}
            end
          rescue
            _ -> {:error, :failed}
          catch
            _, _ -> {:error, :failed}
          end

        send(parent, {:answer, id, result})
      end)

    pending = Map.put(state[:pending] || %{}, ref, id)
    {:ok, %{state | queries: map_size(pending)} |> Map.put(:pending, pending)}
  end

  # A stream frame or message: collect now unless a collection ran in the last 5 s (the
  # tick collects on its own schedule).
  defp start_streaming(%{last_collect: last} = state) when is_integer(last) do
    if System.monotonic_time(:millisecond) - last < @tick_ms,
      do: {:ok, state},
      else: maybe_collect(state)
  end

  defp start_streaming(state), do: maybe_collect(state)

  # Collects in a task; its answer arrives as `{:values, map}`.
  defp maybe_collect(%{collecting?: false} = state) do
    if streaming?(state) do
      parent = self()
      uuid = state.link_uuid

      {:ok, pid} =
        Task.start(fn ->
          values =
            try do
              collect(uuid)
            rescue
              _ -> %{}
            catch
              _, _ -> %{}
            end

          send(parent, {:values, self(), values})
        end)

      state = %{state | collecting?: true, last_collect: System.monotonic_time(:millisecond)}
      {:ok, Map.put(state, :collector, pid)}
    else
      {:ok, state}
    end
  end

  defp maybe_collect(state), do: {:ok, state}

  # Collected, then filtered again by what is switched on now: an item switched off (or a
  # link paused) while its collector ran is not sent.
  defp collect(uuid) do
    with %Link{status: "active"} = link <- ConsoleAgent.get_link(uuid),
         values = Live.values(link),
         %Link{status: "active"} = now <- ConsoleAgent.get_link(uuid) do
      Map.take(values, Items.enabled_keys(now))
    else
      _ -> %{}
    end
  end

  # A collection that never answered (hung) is stopped after 30 s.
  defp unstick(%{collecting?: true, last_collect: last} = state) when is_integer(last) do
    if System.monotonic_time(:millisecond) - last > 30_000 do
      if is_pid(state[:collector]), do: Process.exit(state[:collector], :kill)
      %{state | collecting?: false} |> Map.put(:collector, nil)
    else
      state
    end
  end

  defp unstick(state), do: state

  # `maybe_collect/1` answered `{:ok, state}`; ping when nothing went out for 20 s.
  defp maybe_ping({:ok, state}) do
    now = System.monotonic_time(:millisecond)

    if now - state.last_sent >= @ping_ms,
      do: {:reply, :ping, %{state | last_sent: now}},
      else: {:ok, state}
  end

  defp streaming?(%{stream_until: until}) when is_integer(until), do: until > now()
  defp streaming?(_state), do: false

  # Not always connected, no stream for a while: time to go.
  defp done?(%{always?: true}), do: false

  defp done?(state) do
    not streaming?(state) and
      now() - max(state.idle_since, state.stream_until || 0) > @idle_grace_seconds
  end

  defp until(ttl) when is_integer(ttl) and ttl > 0, do: now() + ttl
  defp until(_ttl), do: nil

  defp schedule_tick, do: Process.send_after(self(), :tick, @tick_ms)

  defp now, do: System.system_time(:second)
end
