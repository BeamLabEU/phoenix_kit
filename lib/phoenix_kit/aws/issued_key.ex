defmodule PhoenixKit.AWS.IssuedKey do
  @moduledoc """
  The access key `PhoenixKit.AWS.IamProvisioner` made for an IAM user: AWS shows
  its secret once.

  `inspect/1` shows the access key ID only, so the key can travel in a task
  result or a message without the secret reaching a log. It is turned into the
  attributes of a connection only at the call that saves it
  (`to_connection_attrs/2`).
  """

  @derive {Inspect, only: [:access_key_id]}
  @enforce_keys [:access_key_id, :secret_access_key]
  defstruct [:access_key_id, :secret_access_key]

  @type t :: %__MODULE__{access_key_id: String.t(), secret_access_key: String.t()}

  @doc "The key as the connection attributes of an Amazon SES connection in `region`."
  @spec to_connection_attrs(t(), String.t()) :: %{String.t() => String.t()}
  def to_connection_attrs(%__MODULE__{} = key, region) when is_binary(region) do
    %{
      "access_key" => key.access_key_id,
      "secret_key" => key.secret_access_key,
      "aws_region" => region
    }
  end

  @doc "The key as a `PhoenixKit.AWS.KeyPair`."
  @spec to_key_pair(t()) :: PhoenixKit.AWS.KeyPair.t()
  def to_key_pair(%__MODULE__{} = key),
    do: PhoenixKit.AWS.KeyPair.new(key.access_key_id, key.secret_access_key)
end
