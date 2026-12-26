defmodule PhoenixKit.ConsoleAgent.CheckIn do
  @moduledoc """
  One check-in of a link: the signed report a site sends its console, and what it does with
  the reply.

  ## The chain token

  The site commits its next token to the link row (`chain_next`) **before** sending, and
  sends `{presented, next}`: `presented` is the last token the console acknowledged
  (`chain_current`, empty on the first check-in). When the console acknowledges, `next`
  becomes current. When the reply is lost, the same pair goes again and the console
  recognises the retry. A copy of the database (staging made from production, a restore
  from backup) presents a token the console has already moved past, and the console sees
  it: forked or quarantined. The site only reports the console's verdict; the console's
  owner decides.

  ## The reply

  * `"ok"` with an `ack`: the token moves on; `next_delay` (seconds) is clamped to
    30 s – 1 h
  * `"revoked"`: the link is paused, the key kept; an admin forgets or re-links
  * `"forked"` / `"quarantined"`: recorded and shown; check-ins go on at the console's pace
  * anything else (a refusal, a 5xx, a proxy's error page, a timeout): a failure, retried
    with back-off up to 5 minutes. **Never** an unlink: only a structured `"revoked"`
    pauses a link.
  """

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Client, Crypto, Items, Link, Live, Notices}
  alias PhoenixKit.Utils.Routes

  @held_statuses Link.held_statuses()
  @min_delay 30
  @max_delay 3_600
  @default_delay 60
  @max_backoff 300

  @doc "The delay bounds, `{min, max}` seconds."
  @spec delay_bounds() :: {pos_integer(), pos_integer()}
  def delay_bounds, do: {@min_delay, @max_delay}

  @doc """
  Runs one check-in of `link` now. Returns `{:ok, link}` when the console accepted it and
  `{:error, reason}` otherwise; either way the link row records the outcome and its next
  due time.
  """
  @spec run(Link.t(), keyword()) :: {:ok, Link.t()} | {:error, term()}
  def run(link, opts \\ [])

  def run(%Link{status: "active"} = link, opts) do
    with {:ok, private} <- ConsoleAgent.private_key(link) |> key_error(link),
         {:ok, link} <- commit_next(link) do
      body = body(link, opts)

      reply =
        Client.post(
          link.console_url,
          "/console/api/v1/check-in",
          "check_in",
          Map.delete(body, "__left"),
          link_id: link.console_link_id,
          public_key: ConsoleAgent.decode!(link.public_key),
          private_key: private,
          req_options: Keyword.get(opts, :req_options, [])
        )

      handle(link, reply, body)
    end
  end

  def run(%Link{}, _opts), do: {:error, :not_active}

  defp key_error({:ok, key}, _link), do: {:ok, key}

  defp key_error({:error, :key_unreadable}, link) do
    record_failure(link, "key_unreadable")
    {:error, :key_unreadable}
  end

  # The successor is stored before it is sent, so a lost reply resends the same pair. Set
  # only where none is committed yet, then read back: two runs at once (they shouldn't: the
  # worker and "Check in now" share the lease) still send the same pair, never two
  # successors of one token, which the console would rightly call a fork.
  defp commit_next(link) do
    ConsoleAgent.repo().update_all(
      from(l in Link, where: l.uuid == ^link.uuid and is_nil(l.chain_next)),
      set: [chain_next: Crypto.random_token()]
    )

    case ConsoleAgent.repo().get(Link, link.uuid) do
      %Link{status: "active", chain_next: next} = fresh when is_binary(next) -> {:ok, fresh}
      _ -> {:error, :not_active}
    end
  end

  # Writes by uuid: a row deleted meanwhile (the link was forgotten) is no crash.
  defp write(link, changes, extra_where \\ nil) do
    changes = Keyword.put(changes, :updated_at, ConsoleAgent.now())
    query = from(l in Link, where: l.uuid == ^link.uuid, select: l)
    query = if extra_where, do: where(query, ^extra_where), else: query

    case ConsoleAgent.repo().update_all(query, set: changes) do
      {1, [updated]} -> {:ok, updated}
      _ -> {:error, :gone}
    end
  end

  @doc false
  # The check-in body; `"__left"` (keys over the console's limits, for `Items.after_ack/3`)
  # is taken off before it is sent.
  def body(link, opts \\ []) do
    %{
      "protocol_version" => ConsoleAgent.protocol_version(),
      "presented" => link.chain_current || "",
      "next" => link.chain_next,
      "capabilities" => %{
        "items" => 1,
        "kinds" => Enum.map(Items.kinds(), &Atom.to_string/1),
        "live" => 1,
        # Check-ins carry the site's notices (`ConsoleAgent.notify/2`) when its console
        # accepts them (`PhoenixKit.ConsoleAgent.Notices`).
        "notices" => 1,
        # Unlink notices carry the chain tokens (`ConsoleAgent.unlink_body/1`).
        "unlink_token" => 1,
        "wake_path" => wake_path()
      },
      "site" => %{
        "url" => link.bound_url,
        "name" => ConsoleAgent.site_name(),
        "phoenix_kit_version" => PhoenixKit.version()
      },
      "services" => %{}
    }
    |> with_items(link, opts)
  end

  @doc false
  # Never with a locale segment: the wake route is mounted under the URL prefix only, and
  # the process's Gettext locale (an admin's "Check in now" on a translated page, or a
  # primary language served with a prefix) would otherwise send the console to a path
  # that 404s.
  def wake_path, do: Routes.path("/console/wake", locale: :none)

  # While the console holds this installation apart (a copy, or back from a restore), only
  # the heartbeat goes: nothing shared until its owner decides, and no notices.
  defp with_items(body, %Link{last_reply_status: held}, _opts)
       when held in @held_statuses,
       do: body

  # Notices first, so the items' budget counts them.
  defp with_items(body, link, opts),
    do: body |> Notices.add_to_body(link) |> Items.add_to_body(link, opts)

  defp handle(link, {:ok, %{"status" => "ok"} = reply}, body) do
    if acknowledged?(reply, body["next"]) do
      delay = clamp(reply["next_delay"])

      next = body["next"]

      # Only while the token sent is still the committed one.
      link
      |> write(
        [
          chain_current: next,
          chain_next: nil,
          failures: 0,
          last_check_in_at: ConsoleAgent.now(),
          last_success_at: ConsoleAgent.now(),
          last_reply_status: "ok",
          last_error: nil,
          next_due_at: DateTime.add(ConsoleAgent.now(), delay)
        ],
        dynamic([l], l.chain_next == ^next)
      )
      |> tap(fn
        {:ok, link} ->
          Items.after_ack(link, body, reply)
          Notices.after_ack(link, body, reply)
          after_live(link, reply)

        _ ->
          :ok
      end)
    else
      record_failure(link, "no_ack")
      {:error, :no_ack}
    end
  end

  defp handle(link, {:ok, %{"status" => "revoked"}}, _body) do
    write(link,
      status: "paused",
      last_reply_status: "revoked",
      last_check_in_at: ConsoleAgent.now(),
      last_error: nil
    )

    Live.disconnect(link.uuid)

    {:error, :revoked}
  end

  defp handle(link, {:ok, %{"status" => verdict} = reply}, _body)
       when verdict in @held_statuses do
    # Held apart: no live view until the console's owner decides.
    write(link,
      last_reply_status: verdict,
      last_check_in_at: ConsoleAgent.now(),
      last_error: nil,
      next_due_at: DateTime.add(ConsoleAgent.now(), clamp(reply["next_delay"] || 300))
    )

    Live.disconnect(link.uuid)

    {:error, if(verdict == "forked", do: :forked, else: :quarantined)}
  end

  defp handle(link, {:ok, %{"status" => status} = reply}, _body) when is_binary(status) do
    reason = if is_binary(reply["reason"]), do: reply["reason"], else: status
    record_failure(link, String.slice(reason, 0, 64))
    {:error, {:refused, reason}}
  end

  defp handle(link, {:ok, _other}, _body) do
    record_failure(link, "bad_reply")
    {:error, :bad_reply}
  end

  defp handle(link, {:error, reason}, _body) do
    record_failure(link, describe(reason))
    {:error, reason}
  end

  defp acknowledged?(%{"ack" => true}, _next), do: true

  defp acknowledged?(%{"ack" => ack}, next) when is_binary(ack),
    do: Crypto.secure_equal?(ack, Crypto.hash(next))

  defp acknowledged?(_reply, _next), do: false

  @doc false
  def record_failure(link, error) do
    failures = (link.failures || 0) + 1

    ConsoleAgent.transition(link,
      failures: failures,
      last_check_in_at: ConsoleAgent.now(),
      last_error: error,
      last_reply_status: Link.local_status(link, "error"),
      next_due_at: DateTime.add(ConsoleAgent.now(), backoff(failures))
    )
  end

  @doc "The wait after `failures` failures in a row: 30 s doubling to 5 min, with jitter."
  @spec backoff(pos_integer()) :: pos_integer()
  def backoff(failures) do
    base = min(@min_delay * Integer.pow(2, min(failures - 1, 8)), @max_backoff)
    base + :rand.uniform(max(div(base, 5), 1))
  end

  @doc "Clamps a delay the console proposed to 30 s – 1 h (60 s when absent or invalid)."
  @spec clamp(term()) :: pos_integer()
  def clamp(value) when is_integer(value), do: value |> max(@min_delay) |> min(@max_delay)
  def clamp(_value), do: @default_delay

  defp describe({:transport, name}), do: "transport: #{name}"
  defp describe({:http_status, status}), do: "http #{status}"
  defp describe(reason) when is_atom(reason), do: Atom.to_string(reason)

  # Live view, from an acknowledged reply: `go_live` (the console could not wake this site,
  # someone is looking), "Always stay connected", and the console's suggestion to turn that
  # on (kept in the settings for the page to show; only the site admin turns it on).
  defp after_live(link, reply) do
    directives = if is_map(reply["directives"]), do: reply["directives"], else: %{}
    suggests? = directives["suggest_always_connected"] == true
    settings = link.settings || %{}

    if suggests? != (settings["console_suggests_always"] == true) do
      Items.update_settings(link.uuid, &Map.put(&1, "console_suggests_always", suggests?))
    end

    # As the link is now: paused or forgotten while this check-in ran, it doesn't go live.
    case ConsoleAgent.get_link(link.uuid) do
      %Link{status: "active"} = now ->
        case reply["go_live"] do
          ttl when is_integer(ttl) and ttl > 0 -> Live.ensure_connected(now, ttl)
          _ -> if Live.always_connected?(now), do: Live.ensure_connected(now)
        end

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end
end
