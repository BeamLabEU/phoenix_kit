defmodule PhoenixKit.ConsoleAgent.Client do
  @moduledoc """
  The HTTP side of the agent: one signed POST to a console, bounded in every direction.

  * 5 s to connect and between reply chunks, 20 s for the whole request, no retries (the scheduler decides when to try again), no redirects
  * the reply is read up to 64 KB and must be a JSON object
  * any failure is an error tuple, never a raise

  Tests (and only tests) pass Req options through `config :phoenix_kit,
  :console_agent_req_options` (e.g. `plug: {Req.Test, Stub}`) or the `:req_options` option.
  """

  alias PhoenixKit.ConsoleAgent.Envelope

  @receive_timeout 5_000
  # The whole request, however slowly a console drips its reply.
  @deadline 20_000
  @max_reply_bytes 64 * 1024
  # The structured answers a console may give with a 4xx; anything else on a 4xx is an error.
  @verdicts_4xx ~w(error revoked forked quarantined)

  @doc "The largest reply read, in bytes."
  @spec max_reply_bytes() :: pos_integer()
  def max_reply_bytes, do: @max_reply_bytes

  @doc """
  Signs and posts `body` (a map, sent as JSON) to `console_url <> path` as message `type`.

  Options: `:link_id`, `:public_key`, `:private_key` (required), `:req_options`.
  Returns `{:ok, reply_map}` for a 2xx JSON object, `{:ok, reply_map}` also for a 4xx whose
  body is a protocol reply (`"status"` key: the console's structured answer), and
  `{:error, reason}` otherwise.
  """
  @spec post(String.t(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def post(console_url, path, type, body, opts) do
    url = console_url <> path
    raw = Jason.encode!(body)

    headers =
      Envelope.sign_headers(
        type: type,
        method: "POST",
        url: url,
        link_id: Keyword.get(opts, :link_id, ""),
        public_key: Keyword.fetch!(opts, :public_key),
        private_key: Keyword.fetch!(opts, :private_key),
        body: raw
      )

    req_opts =
      [
        url: url,
        method: :post,
        body: raw,
        headers: headers,
        receive_timeout: @receive_timeout,
        connect_options: [timeout: @receive_timeout],
        retry: false,
        redirect: false,
        decode_body: false,
        into: &collect/2
      ] ++
        Application.get_env(:phoenix_kit, :console_agent_req_options, []) ++
        Keyword.get(opts, :req_options, [])

    case request(req_opts) do
      {:ok, %Req.Response{status: status, body: reply}} -> interpret(status, reply)
      {:error, :deadline} -> {:error, {:transport, :timeout}}
      {:error, exception} -> {:error, {:transport, error_name(exception)}}
    end
  rescue
    exception -> {:error, {:transport, error_name(exception)}}
  end

  @doc """
  An unsigned GET of `console_url <> path`: the console's public discovery endpoints, asked
  before anything is linked. Bounded like `post/5` (5 s, 20 s in all, 64 KB, no retries) and
  redirects are never followed: a 3xx comes back as its status, with `%{"location" => …}`.

  Returns `{:ok, status, body}`, where `body` is the reply decoded when it is a JSON object
  and `nil` otherwise, or `{:error, reason}` when nothing answered.
  """
  @spec get(String.t(), String.t(), keyword()) ::
          {:ok, pos_integer(), map() | nil} | {:error, term()}
  def get(console_url, path, opts \\ []) do
    req_opts =
      [
        url: console_url <> path,
        method: :get,
        receive_timeout: @receive_timeout,
        connect_options: [timeout: @receive_timeout],
        retry: false,
        redirect: false,
        decode_body: false,
        into: &collect/2
      ] ++
        Application.get_env(:phoenix_kit, :console_agent_req_options, []) ++
        Keyword.get(opts, :req_options, [])

    case request(req_opts) do
      # A redirect is answered with where it points (`"location"`), not followed.
      {:ok, %Req.Response{status: status} = response} when status in 300..399 ->
        {:ok, status, %{"location" => List.first(Req.Response.get_header(response, "location"))}}

      {:ok, %Req.Response{status: status, body: body}} when is_binary(body) ->
        case decode(body) do
          {:ok, %{} = map} -> {:ok, status, map}
          _ -> {:ok, status, nil}
        end

      {:ok, %Req.Response{status: status}} ->
        {:ok, status, nil}

      {:error, :deadline} ->
        {:error, {:transport, :timeout}}

      {:error, exception} ->
        {:error, {:transport, error_name(exception)}}
    end
  rescue
    exception -> {:error, {:transport, error_name(exception)}}
  end

  defp request(req_opts) do
    task =
      Task.async(fn ->
        try do
          Req.request(req_opts)
        rescue
          e -> {:error, e}
        catch
          :exit, _ -> {:error, :exit}
        end
      end)

    case Task.yield(task, @deadline) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :deadline}
    end
  end

  # Streams the reply into the response body, stopping past the cap.
  defp collect({:data, data}, {req, resp}) do
    body = if is_binary(resp.body), do: resp.body, else: ""
    body = body <> data

    if byte_size(body) > @max_reply_bytes,
      do: {:halt, {req, %{resp | body: {:too_large, byte_size(body)}}}},
      else: {:cont, {req, %{resp | body: body}}}
  end

  defp interpret(_status, {:too_large, _}), do: {:error, :reply_too_large}

  defp interpret(status, body) when is_binary(body) do
    case decode(body) do
      {:ok, %{} = map} when status in 200..299 -> {:ok, map}
      {:ok, %{"status" => s} = map} when status in 400..499 and s in @verdicts_4xx -> {:ok, map}
      _ -> {:error, {:http_status, status}}
    end
  end

  defp interpret(status, _), do: {:error, {:http_status, status}}

  defp decode(""), do: :error

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, value} -> {:ok, value}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp error_name(%{reason: reason}) when is_atom(reason), do: reason
  defp error_name(%{__struct__: mod}), do: mod |> Module.split() |> List.last()
end
