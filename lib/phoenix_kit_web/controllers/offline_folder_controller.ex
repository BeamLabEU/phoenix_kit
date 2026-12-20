defmodule PhoenixKitWeb.OfflineFolderController do
  @moduledoc """
  A media folder made available offline (`PhoenixKit.Modules.Storage.OfflineFolders`):

    * `GET /api/media/offline/folders/:uuid/summary`: how many pictures, and
      how many bytes, the folder holds alone and with its subfolders, and the
      limits — what the "Make available offline" dialog shows.
    * `GET /api/media/offline/folders/:uuid?subfolders=1`: the download.
    * `GET` / `PUT /api/media/offline/files/:file_uuid/shapes`: a picture's
      drawing, read to merge with (`{"shapes": [...], "revision": "…"}`) and
      written back with that revision (`{"shapes": [...], "revision": "…"}`),
      by the offline field view once the connection is back. A revision the
      drawing is no longer at is `409` with `error` `conflict` and nothing
      written: read again and merge again (`OfflineFolders.save_shapes/4`).

  For the signed-in person only, by Media's own rule for the folder; a folder
  they may not open is a 404, the same as one that does not exist. Over the
  limits: `422` with `error` `too_many` / `too_big`, the number and the limit.
  Never cached: the URLs in it are the person's.
  """
  use PhoenixKitWeb, :controller

  alias PhoenixKit.Modules.Storage.OfflineFolders
  alias PhoenixKit.Users.Auth.Scope

  def summary(conn, %{"uuid" => uuid}) do
    case scope(conn) do
      {:ok, scope} -> answer(conn, OfflineFolders.summary(scope, uuid))
      error -> answer(conn, error)
    end
  end

  def show(conn, %{"uuid" => uuid} = params) do
    subfolders? = params["subfolders"] in ["1", "true"]

    case scope(conn) do
      {:ok, scope} -> answer(conn, OfflineFolders.manifest(scope, uuid, subfolders: subfolders?))
      error -> answer(conn, error)
    end
  end

  # The offline field view sends a picture's drawing back with no LiveView:
  # `GET` the server's shapes now (to merge with), `PUT` the merged list.
  def shapes(conn, %{"file_uuid" => uuid}) do
    case scope(conn) do
      {:ok, scope} ->
        answer(conn, OfflineFolders.shapes(scope, uuid))

      error ->
        answer(conn, error)
    end
  end

  def save_shapes(conn, %{"file_uuid" => uuid} = params) do
    case scope(conn) do
      {:ok, scope} ->
        case OfflineFolders.save_shapes(scope, uuid, params["shapes"], params["revision"]) do
          :ok ->
            answer(conn, {:ok, %{"saved" => true}})

          {:error, :conflict} ->
            conn |> no_store() |> put_status(409) |> json(%{saved: false, error: "conflict"})

          {:error, :partial} ->
            conn |> no_store() |> put_status(500) |> json(%{saved: false})

          error ->
            answer(conn, error)
        end

      error ->
        answer(conn, error)
    end
  end

  defp scope(conn) do
    case conn.assigns[:phoenix_kit_current_scope] do
      %Scope{} = scope ->
        if Scope.authenticated?(scope), do: {:ok, scope}, else: {:error, :no_user}

      _ ->
        case conn.assigns[:phoenix_kit_current_user] do
          %{} = user -> {:ok, Scope.for_user(user)}
          _ -> {:error, :no_user}
        end
    end
  end

  defp answer(conn, {:ok, body}), do: conn |> no_store() |> json(body)

  defp answer(conn, {:error, :no_user}),
    do: conn |> no_store() |> put_status(:unauthorized) |> json(%{error: "unauthorized"})

  defp answer(conn, {:error, {:too_many, count, max}}),
    do:
      conn |> no_store() |> put_status(422) |> json(%{error: "too_many", count: count, max: max})

  defp answer(conn, {:error, {:too_big, bytes, max}}),
    do: conn |> no_store() |> put_status(422) |> json(%{error: "too_big", bytes: bytes, max: max})

  defp answer(conn, {:error, _}),
    do: conn |> no_store() |> put_status(:not_found) |> json(%{error: "not_found"})

  defp no_store(conn), do: put_resp_header(conn, "cache-control", "private, no-store")
end
