defmodule PhoenixKitWeb.ConsoleWakeController do
  @moduledoc """
  `POST /phoenix_kit/console/wake`: the linked console asks this site to open its live
  socket now, because a member opened this site's page there.

  The request is signed with the console's key, which the site saved when it was linked
  (`x-pkc-link` is the id the console gave the link). It carries nothing but a stream
  length, and it can do nothing but make this site connect, early, to the console it is
  already linked to. The answer is the same `202` whatever happened (unknown link, bad
  signature, already connected), so the endpoint tells a stranger nothing.
  """
  use PhoenixKitWeb, :controller

  import Ecto.Query

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{Crypto, Envelope, Link, Live}

  @max_body 4_096

  def wake(conn, _params) do
    with {:ok, body, conn} <- read(conn),
         {:ok, env} <- Envelope.read(conn),
         %Link{} = link <- find(env.link),
         {:ok, key} <- Crypto.decode_public_key(link.console_public_key),
         {:ok, _env} <- Envelope.verify(conn, body, key, "wake") do
      Live.ensure_connected(link, ttl(body))
    end

    accepted(conn)
  rescue
    _ -> accepted(conn)
  end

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
