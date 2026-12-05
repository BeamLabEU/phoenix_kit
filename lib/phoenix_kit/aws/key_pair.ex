defmodule PhoenixKit.AWS.KeyPair do
  @moduledoc """
  An AWS access key pair on its way to a request.

  `inspect/1` shows the key ID only, so the pair can sit in the arguments of a
  task, a message or an error report without the secret reaching a log.
  """

  @derive {Inspect, only: [:access_key_id]}
  @enforce_keys [:access_key_id, :secret_access_key]
  defstruct [:access_key_id, :secret_access_key]

  @type t :: %__MODULE__{access_key_id: String.t(), secret_access_key: String.t()}

  @doc "The pair, with both parts trimmed."
  @spec new(String.t(), String.t()) :: t()
  def new(access_key_id, secret_access_key)
      when is_binary(access_key_id) and is_binary(secret_access_key) do
    %__MODULE__{
      access_key_id: String.trim(access_key_id),
      secret_access_key: String.trim(secret_access_key)
    }
  end

  @doc "The pair as the options `PhoenixKit.AWS.Request` takes."
  @spec to_opts(t()) :: keyword()
  def to_opts(%__MODULE__{access_key_id: id, secret_access_key: secret}) do
    [access_key_id: id, secret_access_key: secret]
  end
end
