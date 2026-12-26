defmodule PhoenixKit.ConsoleAgent.Notices do
  @moduledoc """
  Notices: the site tells its console that something happened, in its own words, and the
  console tells its people. Called through `PhoenixKit.ConsoleAgent.notify/2` and
  `PhoenixKit.ConsoleAgent.resolve/2`:

      PhoenixKit.ConsoleAgent.notify("shelly.signed_out",
        level: :critical,
        title: "Shelly signed out all accounts",
        message: "Boilers can't be controlled until someone signs in again on the Devices page."
      )

      PhoenixKit.ConsoleAgent.resolve("shelly.signed_out", message: "Signed in again.")

  The **key** names the condition (`[a-z0-9_.:-]`, 1–80 characters, starting with a letter
  or digit, never `console.`): a console keeps one open incident per key, so calling
  `notify/2` again while it is open updates it rather than raising a second one, and
  `resolve/2` closes it. Levels are `:info`, `:warning` (the default) and `:critical`. The
  title (required, at most 120 characters) and message (optional, at most 1,000) are plain
  text: no HTML, no Markdown, and a console never makes a link in them clickable. Longer
  text is cut (in code points), with a warning in the log. Never put credentials or personal data in them.

  **Safe to call on every poll.** A call that repeats what the console was last told (same
  key, level, title and message; a `resolve/2` of a key that isn't open) reads the link row
  and writes nothing, so a health check can call it every time it runs.

  ## Off until the site admin switches it on

  Like every item, notices are off for a link until a site admin turns on "Notices" on
  Settings → Console (`set_sharing/2`): deploying code that calls `notify/2` doesn't start
  sending text to a console by itself. While off, `notify/2` answers
  `{:error, :not_shared}` and keeps nothing.

  ## Delivery

  `notify/2` writes the notice into the link's **outbox** (`settings["outbox"]`, under the
  row lock) and asks for an early check-in: within 15 s of the last one, not after the full
  delay. Notices travel only inside signed check-ins, so they share the chain token that
  tells a copy of the site's database from the site (a copy is held apart, and sends
  nothing but its heartbeat). The console acknowledges each notice by id
  (`"notices_ack"`), and only then does it leave the outbox; a lost reply sends it again,
  and the console recognises it. A notice the console refuses for good
  (`"notices_refused"`: invalid, or notices from this site blocked by its owner) leaves
  too, and the settings page shows why. Anything else stays and goes with the next
  check-ins, however long the console is away: nothing in the outbox expires.

  Each notice is an event with its own `id` and a per-link `seq`. Two notices for one key
  that wait together and say the same thing happened (an open followed by a newer open)
  become one, the newer; an open and a resolve both go, so a condition that came and went
  between two check-ins still reaches the console.

  At most #{50} notices wait per link (`{:error, :outbox_full}`; a `resolve/2` has 10 more
  places and 16 KB more, so a condition can usually be closed), and at most 16 KB of them
  go in one check-in, ahead of items: those no check-in carried yet first, so notices the
  console keeps putting off (over its limits) never hold back newer ones.

  ## Console support

  A console that accepts notices says so in every reply (`capabilities.notices`). Until a
  link's console has answered once, notices wait; a console that answers without the
  capability gets none (`{:error, :console_unsupported}`), and what waited stays until it
  gains it or an admin discards it.
  """

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckInWorker, Crypto, Items, Link}

  require Logger

  @levels ~w(info warning critical)
  @key ~r/\A[a-z0-9][a-z0-9_.:\-]{0,79}\z/
  @max_title 120
  @max_message 1_000
  @max_outbox 50
  @resolve_reserve 10
  @max_outbox_bytes 96 * 1024
  @resolve_reserve_bytes 16 * 1024
  @max_known 200
  @body_bytes 16 * 1024
  @body_count 20
  @early_gap 15
  @max_refused_log 10

  @type level :: :info | :warning | :critical

  @doc "The levels a notice may have."
  @spec levels() :: [level()]
  def levels, do: Enum.map(@levels, &String.to_existing_atom/1)

  @doc """
  Raises (or updates) the notice `key` on every link that shares notices. Options:
  `:level` (`:info | :warning | :critical`, default `:warning`), `:title` (required),
  `:message`.

  Returns `:ok` when the notice is waiting for the console (or the console was already
  told exactly this), `{:error, :invalid}` for a bad key, level or title,
  `{:error, :not_linked}` with no active or paused link, `{:error, :not_shared}` while
  notices are off for the link, `{:error, :console_unsupported}` when its console doesn't
  accept notices, and `{:error, :outbox_full}`.
  """
  @spec notify(String.t(), keyword()) :: :ok | {:error, atom()}
  def notify(key, opts \\ []) do
    with {:ok, event} <- build(key, "open", opts) do
      deliver(event)
    end
  end

  @doc """
  Says the condition `key` is over. Option `:message` (what changed). `:ok` also when `key`
  isn't open (nothing is sent).
  """
  @spec resolve(String.t(), keyword()) :: :ok | {:error, atom()}
  def resolve(key, opts \\ []) do
    with {:ok, event} <- build(key, "resolved", opts) do
      deliver(event)
    end
  end

  # ── building and checking ──────────────────────────────────────────────

  defp build(key, state, opts) when is_binary(key) and is_list(opts) do
    level = Keyword.get(opts, :level, :warning)
    title = opts |> Keyword.get(:title) |> text(@max_title, key, :title)
    message = opts |> Keyword.get(:message) |> text(@max_message, key, :message)

    cond do
      not valid_key?(key) ->
        Logger.warning("ConsoleAgent.notify: invalid key #{inspect(key)}")
        {:error, :invalid}

      level not in levels() ->
        Logger.warning("ConsoleAgent.notify: #{key} has level #{inspect(level)}")
        {:error, :invalid}

      state == "open" and title in [nil, ""] ->
        Logger.warning("ConsoleAgent.notify: #{key} needs a title")
        {:error, :invalid}

      true ->
        event =
          %{"key" => key, "state" => state, "level" => Atom.to_string(level)}
          |> put_text("title", if(state == "open", do: title))
          |> put_text("message", message)

        {:ok, Map.put(event, "hash", fingerprint(event))}
    end
  end

  defp build(_key, _state, _opts), do: {:error, :invalid}

  @doc "Whether `key` is a notice key a site may use."
  @spec valid_key?(term()) :: boolean()
  def valid_key?(key) when is_binary(key),
    do: Regex.match?(@key, key) and not String.starts_with?(key, "console.")

  def valid_key?(_key), do: false

  defp put_text(event, _field, nil), do: event
  defp put_text(event, _field, ""), do: event
  defp put_text(event, field, value), do: Map.put(event, field, value)

  # Plain text: valid UTF-8, no NUL or other control characters (line breaks kept in a
  # message, none in a title), no bidirectional overrides, cut to `max` code points.
  defp text(nil, _max, _key, _field), do: nil

  defp text(value, max, key, field) when is_binary(value) do
    cleaned = clean(value, field)

    # Code points, as the console's columns count them (a grapheme may hold many).
    points = String.codepoints(cleaned)

    if length(points) > max do
      Logger.warning("ConsoleAgent.notify: #{key}'s #{field} is cut to #{max} characters")
      points |> Enum.take(max) |> Enum.join() |> String.trim()
    else
      cleaned
    end
  end

  defp text(value, max, key, field) when is_number(value),
    do: text(to_string(value), max, key, field)

  defp text(_value, _max, _key, _field), do: nil

  @controls ~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}-\x{009F}\x{200B}-\x{200F}\x{202A}-\x{202E}\x{2060}-\x{2064}\x{2066}-\x{2069}\x{061C}\x{FEFF}\x{00AD}\x{034F}\x{115F}\x{1160}\x{17B4}\x{17B5}\x{180B}-\x{180F}\x{3164}\x{FFA0}\x{E0000}-\x{E007F}]/u

  @doc false
  def clean(value, field) do
    value =
      value
      |> String.replace_invalid()
      |> String.replace(~r/\r\n?|[\x{2028}\x{2029}\x{0085}]/u, "\n")
      |> String.replace(@controls, "")

    case field do
      :title ->
        value |> String.replace(~r/\s+/u, " ") |> String.trim()

      _ ->
        value
        |> String.replace(~r/[\t ]+/u, " ")
        |> String.replace(~r/\n{3,}/u, "\n\n")
        |> String.trim()
    end
  end

  defp fingerprint(event) do
    [event["state"], event["level"], event["title"] || "", event["message"] || ""]
    |> Enum.join(<<0>>)
    |> Crypto.hash()
  end

  # ── the outbox ─────────────────────────────────────────────────────────

  defp deliver(event) do
    case links() do
      [] ->
        {:error, :not_linked}

      links ->
        results = Enum.map(links, &deliver_to(&1, event))

        if Enum.member?(results, :ok), do: :ok, else: hd(results)
    end
  end

  # One console at a time (`ConsoleAgent.start_linking/3`), but the table allows several.
  defp links do
    ConsoleAgent.repo().all(from(l in Link, where: l.status in ["active", "paused"]))
  end

  defp deliver_to(%Link{} = link, event) do
    cond do
      not sharing?(link) ->
        {:error, :not_shared}

      unsupported?(link) ->
        {:error, :console_unsupported}

      # Cheap path: what the console was last told, or what waits already. No lock, no write.
      unchanged?(link.settings || %{}, event) ->
        :ok

      true ->
        enqueue(link, event)
    end
  end

  @doc "Whether `link` shares notices (Settings → Console → Notices)."
  @spec sharing?(Link.t()) :: boolean()
  def sharing?(%Link{settings: settings}), do: Map.get(settings || %{}, "notices") == true

  @doc """
  The console has answered and doesn't accept notices: its last acknowledged reply named
  no `notices` capability (or none at all, as an older console's does). Unknown (no reply
  yet) is not unsupported.
  """
  @spec unsupported?(Link.t()) :: boolean()
  def unsupported?(%Link{} = link),
    do: Items.console_answered?(link) and not supported_caps?(Items.console_capabilities(link))

  @doc "Whether the console of `link` said it accepts notices."
  @spec supported?(Link.t()) :: boolean()
  def supported?(%Link{} = link), do: supported_caps?(Items.console_capabilities(link))

  defp supported_caps?(caps), do: match?(n when is_integer(n) and n >= 1, caps["notices"])

  # The last state of `key` the site queued or the console accepted is this one already.
  # A resolve of a key never opened (or already resolved) is no news either.
  # Keys whose last state the console may not hold: the next call of either state goes.
  defp unknown(known, keys),
    do: Enum.reduce(keys, known, &Map.put(&2, &1, %{"s" => "?"}))

  defp unchanged?(settings, %{"key" => key, "state" => state, "hash" => hash}) do
    known = get_in(settings, ["notice_keys", key])

    case {state, known} do
      {"resolved", nil} -> true
      {"resolved", %{"s" => "resolved"}} -> true
      {_, %{"h" => ^hash}} -> true
      _ -> false
    end
  end

  defp enqueue(link, event) do
    result =
      Items.update_settings(link.uuid, fn settings ->
        cond do
          not (Map.get(settings, "notices") == true) ->
            throw({:notice, :not_shared})

          unchanged?(settings, event) ->
            throw({:notice, :unchanged})

          true ->
            put_event(settings, event)
        end
      end)

    case result do
      {:ok, link} ->
        hurry(link.uuid)
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  catch
    {:notice, :unchanged} -> :ok
    {:notice, reason} -> {:error, reason}
  end

  defp put_event(settings, event) do
    # Never lower than the clock (milliseconds): a restored database, whose counter went
    # back, still numbers its new notices above what the console holds.
    seq = max(Map.get(settings, "notice_seq", 0) + 1, System.os_time(:millisecond))
    outbox = Map.get(settings, "outbox", [])

    # A newer open of a key whose open is still waiting says the same thing happened, with
    # newer words: it takes the older one's place. An open and a resolve both go.
    state = event["state"]

    outbox =
      case outbox |> Enum.filter(&(&1["key"] == event["key"])) |> List.last() do
        %{"state" => ^state, "id" => id} -> Enum.reject(outbox, &(&1["id"] == id))
        _ -> outbox
      end

    {room, bytes} =
      if event["state"] == "resolved",
        do: {@max_outbox + @resolve_reserve, @max_outbox_bytes + @resolve_reserve_bytes},
        else: {@max_outbox, @max_outbox_bytes}

    entry =
      event
      |> Map.delete("hash")
      |> Map.merge(%{
        "id" => Crypto.random_token(),
        "seq" => seq,
        "at" => DateTime.to_iso8601(ConsoleAgent.now())
      })

    outbox = outbox ++ [entry]

    if length(outbox) > room or byte_size(JSON.encode!(outbox)) > bytes,
      do: throw({:notice, :outbox_full})

    settings
    |> Map.put("outbox", outbox)
    |> Map.put("notice_seq", seq)
    |> Map.put("notice_keys", remember(Map.get(settings, "notice_keys", %{}), event, seq))
  end

  # What was last said of each key, for the cheap path. A cache of what the site sent, not
  # data: past #{@max_known} keys the oldest resolved (or unknown) ones are forgotten; a
  # forgotten key's next open is sent, its next resolve is not (nothing open to close).
  defp remember(known, %{"key" => key, "state" => state, "hash" => hash}, seq) do
    known = Map.put(known, key, %{"s" => state, "h" => hash, "q" => seq})

    if map_size(known) > @max_known do
      drop =
        known
        |> Enum.filter(fn {_k, v} -> v["s"] in ["resolved", "?"] end)
        |> Enum.sort_by(fn {_k, v} -> v["q"] || 0 end)
        |> Enum.take(map_size(known) - @max_known)
        |> Enum.map(&elem(&1, 0))

      Map.drop(known, drop)
    else
      known
    end
  end

  @doc "The notices waiting for the console of `link`, oldest first."
  @spec waiting(Link.t()) :: [map()]
  def waiting(%Link{settings: settings}), do: Map.get(settings || %{}, "outbox", [])

  @doc "The last notices the console refused for good, newest first (`id`, `key`, `reason`, `at`)."
  @spec refused(Link.t()) :: [map()]
  def refused(%Link{settings: settings}), do: Map.get(settings || %{}, "notices_refused", [])

  @doc "How many notices the console of `link` acknowledged since notices were switched on."
  @spec delivered(Link.t()) :: non_neg_integer()
  def delivered(%Link{settings: settings}), do: Map.get(settings || %{}, "notices_delivered", 0)

  @doc """
  Switches notices on or off for a link. Off keeps what waits (an admin discards it with
  `discard/1`) and sends nothing until it is on again.
  """
  @spec set_sharing(Link.t(), boolean()) :: {:ok, Link.t()} | {:error, term()}
  def set_sharing(%Link{uuid: uuid}, on?) when is_boolean(on?) do
    with {:ok, link} <- Items.update_settings(uuid, &Map.put(&1, "notices", on?)) do
      if on?, do: hurry(uuid)
      {:ok, link}
    end
  end

  @doc """
  Discards what waits in the outbox of `link`, by hand (Settings → Console). Its keys are
  marked unknown, so the next `notify/2` or `resolve/2` of one of them is sent again (the
  console may hold an open incident the discarded resolve would have closed).
  """
  @spec discard(Link.t()) :: {:ok, Link.t()} | {:error, term()}
  def discard(%Link{uuid: uuid}) do
    Items.update_settings(uuid, fn settings ->
      keys = settings |> Map.get("outbox", []) |> Enum.map(& &1["key"])

      settings
      |> Map.put("outbox", [])
      |> Map.update("notice_keys", %{}, &unknown(&1, keys))
    end)
  end

  # ── on the wire ────────────────────────────────────────────────────────

  @doc false
  # The notices a check-in of `link` carries: oldest unsent first, at most #{@body_count} and
  # #{div(@body_bytes, 1024)} KB, only while notices are on and the console accepts them.
  # Added before the items, so the items' budget counts them.
  def add_to_body(body, %Link{} = link) do
    with true <- sharing?(link) and supported?(link),
         [_ | _] = outbox <- waiting(link) do
      # Those no check-in carried yet go first, then the ones the console put off: a batch
      # it keeps putting off (over its limits) never holds back what came after it.
      sent = Map.get(link.settings || %{}, "notice_seq_sent", 0)
      outbox = Enum.sort_by(outbox, &{(&1["seq"] || 0) <= sent, &1["seq"] || 0})

      # Two brackets, and a comma or nothing per entry.
      {batch, _} =
        Enum.reduce_while(outbox, {[], 2}, fn entry, {acc, used} ->
          size = byte_size(JSON.encode!(entry)) + 1

          if length(acc) >= @body_count or used + size > @body_bytes,
            do: {:halt, {acc, used}},
            else: {:cont, {[entry | acc], used + size}}
        end)

      case batch do
        [] -> body
        batch -> Map.put(body, "notices", Enum.reverse(batch))
      end
    else
      _ -> body
    end
  end

  @doc false
  # After an acknowledged check-in: the notices the console stored (`notices_ack`) or
  # refused for good (`notices_refused`, `%{id => reason}`) leave the outbox, by id (one
  # queued meanwhile, even for the same key, stays). Nothing else is removed.
  def after_ack(%Link{uuid: uuid}, body, reply) do
    sent = Map.get(body, "notices", [])

    if sent != [] do
      sent_ids = MapSet.new(sent, & &1["id"])
      acked = reply |> Map.get("notices_ack") |> ids() |> Enum.filter(&(&1 in sent_ids))

      refused =
        case reply["notices_refused"] do
          %{} = map ->
            for {id, reason} <- map, id in sent_ids, into: %{}, do: {id, reason(reason)}

          _ ->
            %{}
        end

      gone = MapSet.new(acked ++ Map.keys(refused))

      Items.update_settings(uuid, fn settings ->
        settings
        |> Map.put(
          "notice_seq_sent",
          max(Map.get(settings, "notice_seq_sent", 0), sent_seq(body))
        )
        |> settle(sent, gone, refused)
      end)
    end

    :ok
  rescue
    e ->
      Logger.warning("ConsoleAgent: recording delivered notices failed: #{inspect(e.__struct__)}")
      :ok
  end

  defp settle(settings, sent, gone, refused) do
    outbox = Map.get(settings, "outbox", [])
    {left, removed} = Enum.split_with(outbox, &(&1["id"] not in gone))

    log =
      for entry <- sent, Map.has_key?(refused, entry["id"]) do
        %{
          "id" => entry["id"],
          "key" => entry["key"],
          "reason" => refused[entry["id"]],
          "at" => DateTime.to_iso8601(ConsoleAgent.now())
        }
      end

    # A refused key is marked unknown, so the next call of it is tried again (the owner may
    # unblock the site, and a refused resolve may have left an incident open there).
    refused_keys = for e <- removed, Map.has_key?(refused, e["id"]), do: e["key"]
    still_waiting = MapSet.new(left, & &1["key"])
    delivered = Enum.count(removed, &(not Map.has_key?(refused, &1["id"])))

    settings
    |> Map.put("outbox", left)
    |> Map.update("notices_delivered", delivered, &(&1 + delivered))
    |> Map.put(
      "notices_refused",
      Enum.take(Enum.reverse(log) ++ Map.get(settings, "notices_refused", []), @max_refused_log)
    )
    |> Map.update("notice_keys", %{}, fn known ->
      unknown(known, Enum.reject(refused_keys, &MapSet.member?(still_waiting, &1)))
    end)
  end

  defp ids(list) when is_list(list), do: list |> Enum.filter(&is_binary/1) |> Enum.take(200)
  defp ids(_), do: []

  defp reason(r) when is_binary(r), do: String.slice(r, 0, 40)
  defp reason(_), do: "refused"

  # ── an early check-in ─────────────────────────────────────────────────

  @doc false
  # Brings the next check-in of `link_uuid` forward to 15 s after the last one (at least
  # 2 s from now), when notices wait that the last check-in didn't carry. Only on a healthy
  # link: one backing off after failures keeps its back-off, and one checking in right now
  # is brought forward by `CheckInWorker` when that check-in ends.
  def hurry(link_uuid) do
    case ConsoleAgent.repo().get(Link, link_uuid) do
      %Link{status: "active", failures: 0} = link ->
        if early?(link), do: bring_forward(link)
        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  @doc false
  # Whether notices wait that no check-in has carried yet (a check-in that carried them and
  # whose reply was lost is retried on the normal schedule).
  def early?(%Link{} = link) do
    held? = link.last_reply_status in Link.held_statuses()
    sent = Map.get(link.settings || %{}, "notice_seq_sent", 0)

    sharing?(link) and supported?(link) and not held? and
      Enum.any?(waiting(link), &((&1["seq"] || 0) > sent))
  end

  defp bring_forward(link) do
    now = ConsoleAgent.now()
    soon = DateTime.add(now, 2)

    soon =
      case link.last_check_in_at do
        %DateTime{} = last ->
          after_last = DateTime.add(last, @early_gap)
          if DateTime.compare(after_last, soon) == :gt, do: after_last, else: soon

        nil ->
          soon
      end

    {count, _} =
      ConsoleAgent.repo().update_all(
        from(l in Link,
          where: l.uuid == ^link.uuid and l.status == "active" and l.failures == 0,
          where: is_nil(l.lease_until) or l.lease_until < ^now,
          where: is_nil(l.next_due_at) or l.next_due_at > ^soon
        ),
        set: [next_due_at: soon]
      )

    if count == 1, do: CheckInWorker.schedule(%{link | next_due_at: soon})
  end

  @doc false
  # The highest `seq` a check-in body carried, for `early?/1` (written when it is
  # acknowledged, in `after_ack/3`'s bookkeeping).
  def sent_seq(body) do
    body |> Map.get("notices", []) |> Enum.map(&(&1["seq"] || 0)) |> Enum.max(fn -> 0 end)
  end
end
