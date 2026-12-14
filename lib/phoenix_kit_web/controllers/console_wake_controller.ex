defmodule PhoenixKitWeb.ConsoleWakeController do
  @moduledoc """
  `POST /phoenix_kit/console/wake`: the linked console asks this site to open its live
  socket now, because a member opened this site's page there.

  The request is signed with the console's key, which the site saved when it was linked
  (`x-pkc-link` is the id the console gave the link). It carries nothing but a stream
  length, and it can do nothing but make this site connect, early, to the console it is
  already linked to. The answer is the same `202` whatever happened (unknown link, bad
  signature, already connected), so the endpoint tells a stranger nothing.

  Before anything touches the database: at most 30 requests a minute per client network,
  and the message type and timestamp must be right. After the signature: the nonce is used
  once on this node (`RateLimiter.Backend`, 2 minutes), so a captured wake can't be played
  again to restart streaming. (Across nodes a replay could start one more stream within
  the 60 s window: harmless, the socket only goes to this site's own console.)
  """
  use PhoenixKitWeb, :controller

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Crypto, Envelope, Link, Live}
  alias PhoenixKit.Users.RateLimiter.Backend
  alias PhoenixKit.Utils.IpAddress

  @max_body 4_096

  def wake(conn, _params) do
    with :ok <- allow(conn),
         {:ok, body, conn} <- read(conn),
         {:ok, env} <- Envelope.read(conn),
         true <- plausible?(env),
         %Link{} = link <- find(env.link),
         {:ok, key} <- Crypto.decode_public_key(link.console_public_key),
         {:ok, env} <- Envelope.verify(conn, body, key, "wake"),
         {:allow, _} <- Backend.hit("console_wake:nonce:" <> env.nonce, 120_000, 1) do
      Live.ensure_connected(link, ttl(body))
    end

    accepted(conn)
  rescue
    _ -> accepted(conn)
  end

  defp allow(conn) do
    network = conn |> IpAddress.extract_from_conn() |> IpAddress.network()

    case Backend.hit("console_wake:ip:#{network}", 60_000, 30) do
      {:allow, _} -> :ok
      {:deny, _} -> :denied
    end
  end

  # The cheap checks of `Envelope.verify/5`, before the link lookup.
  defp plausible?(%{type: "wake", ts: ts, nonce: nonce}) when byte_size(nonce) <= 64 do
    case Integer.parse(ts) do
      {ts, ""} -> abs(System.system_time(:second) - ts) <= Envelope.skew_seconds()
      _ -> false
    end
  end

  defp plausible?(_env), do: false

  defp read(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn) do
    case Plug.Conn.read_body(conn, length: @max_body) do
      {:ok, body, conn} -> {:ok, body, conn}
      _ -> :error
    end
  end

  defp read(%Plug.Conn{body_params: params} = conn) when params == %{} do
    case Plug.Conn.read_body(conn, length: @max_body) do
      {:ok, body, conn} -> {:ok, body, conn}
      _ -> :error
    end
  end

  defp read(_conn), do: :error

  defp find(console_link_id) when is_binary(console_link_id) and console_link_id != "" do
    ConsoleAgent.repo().one(
      from(l in Link, where: l.console_link_id == ^console_link_id and l.status == "active")
    )
  end

  defp find(_id), do: nil

  defp ttl(body) do
    case Jason.decode(body) do
      {:ok, %{"ttl" => ttl}} when is_integer(ttl) and ttl > 0 -> ttl
      _ -> 120
    end
  end

  defp accepted(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(202, ~s({"status":"accepted"}))
  end
end
