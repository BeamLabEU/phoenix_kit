defmodule PhoenixKit.ConsoleAgent.Crypto do
  @moduledoc """
  The primitives of the console protocol: Ed25519 key pairs, signatures, key ids, random
  tokens and their hashes. Shared by the site side (`PhoenixKit.ConsoleAgent`) and a
  console (`PhoenixKitConsole`), so both compute every value the same way.

  Binary values travel as unpadded base64url (`encode/1`, `decode/1`).
  """

  @type public_key :: binary()
  @type private_key :: binary()

  @doc "A new Ed25519 key pair, `{public, private}` (32 bytes each)."
  @spec generate_key_pair() :: {public_key(), private_key()}
  def generate_key_pair, do: :crypto.generate_key(:eddsa, :ed25519)

  @doc "The Ed25519 signature of `message` (64 bytes)."
  @spec sign(binary(), private_key()) :: binary()
  def sign(message, private_key) when is_binary(message) and byte_size(private_key) == 32,
    do: :crypto.sign(:eddsa, :none, message, [private_key, :ed25519])

  @doc "Whether `signature` is a valid Ed25519 signature of `message` by `public_key`."
  @spec verify(binary(), binary(), public_key()) :: boolean()
  def verify(message, signature, public_key)
      when is_binary(message) and byte_size(signature) == 64 and byte_size(public_key) == 32 do
    :crypto.verify(:eddsa, :none, message, signature, [public_key, :ed25519])
  rescue
    _ -> false
  end

  def verify(_message, _signature, _public_key), do: false

  @doc """
  The id of a public key: the first 16 bytes of its SHA-256, base64url. Stable, short, and
  what a person compares as the key's fingerprint.
  """
  @spec key_id(public_key()) :: String.t()
  def key_id(public_key) when byte_size(public_key) == 32,
    do: :crypto.hash(:sha256, public_key) |> binary_part(0, 16) |> encode()

  @doc """
  A fingerprint for people to compare: the first 10 bytes of the key's SHA-256 in upper-case
  hex, groups of four (`1A2B 3C4D …`). Hex, because base64url carries `-` and `_` of its own.
  """
  @spec fingerprint(public_key()) :: String.t()
  def fingerprint(public_key) do
    :crypto.hash(:sha256, public_key)
    |> binary_part(0, 10)
    |> Base.encode16()
    |> String.graphemes()
    |> Enum.chunk_every(4)
    |> Enum.map_join(" ", &Enum.join/1)
  end

  @doc "A random token of `bytes` bytes (default 32), base64url."
  @spec random_token(pos_integer()) :: String.t()
  def random_token(bytes \\ 32), do: bytes |> :crypto.strong_rand_bytes() |> encode()

  @doc "The SHA-256 of a token, base64url: what is stored instead of the token itself."
  @spec hash(binary()) :: String.t()
  def hash(value) when is_binary(value), do: :crypto.hash(:sha256, value) |> encode()

  @doc "Compares two binaries in constant time."
  @spec secure_equal?(binary() | nil, binary() | nil) :: boolean()
  def secure_equal?(a, b) when is_binary(a) and is_binary(b) and byte_size(a) == byte_size(b),
    do: :crypto.hash_equals(a, b)

  def secure_equal?(_a, _b), do: false

  @doc "Unpadded base64url."
  @spec encode(binary()) :: String.t()
  def encode(bin) when is_binary(bin), do: Base.url_encode64(bin, padding: false)

  @doc "Decodes unpadded (or padded) base64url; `:error` on anything else."
  @spec decode(term()) :: {:ok, binary()} | :error
  def decode(value) when is_binary(value) do
    Base.url_decode64(value, padding: false)
  rescue
    _ -> :error
  end

  def decode(_value), do: :error

  @doc "Decodes a base64url public key of exactly 32 bytes."
  @spec decode_public_key(term()) :: {:ok, public_key()} | :error
  def decode_public_key(value) do
    case decode(value) do
      {:ok, key} when byte_size(key) == 32 -> {:ok, key}
      _ -> :error
    end
  end
end
