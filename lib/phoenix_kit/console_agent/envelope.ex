defmodule PhoenixKit.ConsoleAgent.Envelope do
  @moduledoc """
  The signed envelope of every console protocol request, in both directions (a site to its
  console now; a console to a site from live view on).

  The signature covers one canonical string, built from:

      pkconsole-v1
      <message type>          e.g. "check_in", "link_exchange", "wake"
      <HTTP method>           upper case
      <host>                  lower case, without port
      <path>                  the raw request path, without query
      <link id>               "" while enrolling
      <key id>                `Crypto.key_id/1` of the signing key
      <unix timestamp>        seconds
      <nonce>                 random, single use within the clock window
      <body hash>             base64url SHA-256 of the raw body bytes as sent

  joined with `"\\n"`. The values travel in the `x-pkc-*` headers. A receiver rebuilds the
  string from what *it* saw (its own host and path, the bytes it read) and checks the
  signature, so a body, path or host changed on the way fails. Replays inside the window are
  stopped by the receiver remembering nonces (`verify/3` returns the nonce; storing it is the
  receiver's job), outside it by the timestamp.

  The body is sent as `application/octet-stream` (JSON inside), so a host's `Plug.Parsers`
  passes it through unparsed and the receiver hashes exactly the bytes that were signed.
  """

  alias PhoenixKit.ConsoleAgent.Crypto

  @version "pkconsole-v1"
  @skew_seconds 60
  @content_type "application/octet-stream"

  @headers %{
    type: "x-pkc-type",
    link: "x-pkc-link",
    key: "x-pkc-key",
    ts: "x-pkc-ts",
    nonce: "x-pkc-nonce",
    signature: "x-pkc-signature"
  }

  @doc "The content type a signed request is sent with."
  @spec content_type() :: String.t()
  def content_type, do: @content_type

  @doc "How far a timestamp may be from the receiver's clock, in seconds."
  @spec skew_seconds() :: pos_integer()
  def skew_seconds, do: @skew_seconds

  @doc """
  The headers that sign a request.

  Options (all required unless noted): `:type`, `:method`, `:url` (the full URL the request
  goes to), `:link_id` (default `""`), `:public_key`, `:private_key`, `:body` (raw bytes),
  `:now` (unix seconds, default now), `:nonce` (default random).
  """
  @spec sign_headers(keyword()) :: [{String.t(), String.t()}]
  def sign_headers(opts) do
    uri = URI.parse(Keyword.fetch!(opts, :url))
    key_id = Crypto.key_id(Keyword.fetch!(opts, :public_key))
    ts = Keyword.get_lazy(opts, :now, &now/0) |> Integer.to_string()
    nonce = Keyword.get_lazy(opts, :nonce, fn -> Crypto.random_token(18) end)
    link_id = Keyword.get(opts, :link_id) || ""
    type = Keyword.fetch!(opts, :type)

    canonical =
      canonical(%{
        type: type,
        method: Keyword.fetch!(opts, :method),
        host: uri.host,
        path: uri.path || "/",
        link_id: link_id,
        key_id: key_id,
        ts: ts,
        nonce: nonce,
        body: Keyword.fetch!(opts, :body)
      })

    signature = canonical |> Crypto.sign(Keyword.fetch!(opts, :private_key)) |> Crypto.encode()

    [
      {"content-type", @content_type},
      {@headers.type, type},
      {@headers.link, link_id},
      {@headers.key, key_id},
      {@headers.ts, ts},
      {@headers.nonce, nonce},
      {@headers.signature, signature}
    ]
  end

  @doc """
  Reads the envelope's headers from a `Plug.Conn` without checking anything yet: the
  receiver needs the link id and key id to find the key to verify with.
  """
  @spec read(Plug.Conn.t()) :: {:ok, map()} | {:error, :missing_headers}
  def read(%Plug.Conn{} = conn) do
    values = Map.new(@headers, fn {k, h} -> {k, conn |> Plug.Conn.get_req_header(h) |> one()} end)

    cond do
      Enum.any?(Map.values(values), &(&1 == :repeated)) ->
        {:error, :missing_headers}

      Enum.any?([:type, :key, :ts, :nonce, :signature], &(values[&1] in [nil, ""])) ->
        {:error, :missing_headers}

      true ->
        {:ok, %{values | link: values.link || ""}}
    end
  end

  @doc """
  Verifies a request: the message type is `expected_type`, the timestamp is inside the
  window, the key id is `public_key`'s, and the signature covers this conn's method, host,
  path and `body`. Returns the envelope (`:link`, `:key`, `:nonce`, `:ts`, …) for the
  receiver's own checks (link id, nonce reuse).
  """
  @spec verify(Plug.Conn.t(), binary(), Crypto.public_key(), String.t(), keyword()) ::
          {:ok, map()} | {:error, atom()}
  def verify(%Plug.Conn{} = conn, body, public_key, expected_type, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &now/0)

    with {:ok, env} <- read(conn),
         :ok <- check(env.type == expected_type, :wrong_type),
         {:ok, ts} <- parse_ts(env.ts),
         :ok <- check(abs(now - ts) <= @skew_seconds, :stale),
         :ok <- check(Crypto.secure_equal?(env.key, Crypto.key_id(public_key)), :wrong_key),
         {:ok, signature} <- decode_signature(env.signature),
         canonical =
           canonical(%{
             type: env.type,
             method: conn.method,
             host: Keyword.get(opts, :host, conn.host),
             path: conn.request_path,
             link_id: env.link,
             key_id: env.key,
             ts: env.ts,
             nonce: env.nonce,
             body: body
           }),
         :ok <- check(Crypto.verify(canonical, signature, public_key), :bad_signature) do
      {:ok, env}
    end
  end

  @doc "The canonical string that is signed (exposed for tests and other transports)."
  @spec canonical(map()) :: String.t()
  def canonical(%{} = p) do
    Enum.join(
      [
        @version,
        p.type,
        String.upcase(p.method),
        String.downcase(p.host || ""),
        p.path,
        p.link_id,
        p.key_id,
        p.ts,
        p.nonce,
        Crypto.hash(p.body)
      ],
      "\n"
    )
  end

  # A header sent twice is refused, not read as absent: an absent link id means "", which a
  # repeated one must not turn into.
  defp one([]), do: nil
  defp one([value]), do: value
  defp one(_), do: :repeated

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}

  defp parse_ts(value) do
    case Integer.parse(value) do
      {ts, ""} -> {:ok, ts}
      _ -> {:error, :stale}
    end
  end

  defp decode_signature(value) do
    case Crypto.decode(value) do
      {:ok, sig} when byte_size(sig) == 64 -> {:ok, sig}
      _ -> {:error, :bad_signature}
    end
  end

  defp now, do: System.system_time(:second)
end
