defmodule PhoenixKit.AWS.AdminCredentials do
  @moduledoc """
  The temporary admin key an administrator hands over to make the IAM user of an
  Amazon SES connection (`PhoenixKit.AWS.IamProvisioner`).

  `inspect/1` shows the access key ID only. The secret and the session token sit
  in tasks, messages and error reports, and none of them may print: the
  `Inspect` derive is what keeps them out of a crash report's arguments and of a
  `Last message` line. Keep them in this struct from the moment they come off the
  form; never in an assign, a log line, an error term or a telemetry event.
  """

  alias PhoenixKit.AWS.SetupScript

  @derive {Inspect, only: [:access_key_id]}
  @enforce_keys [:access_key_id, :secret_access_key]
  defstruct [:access_key_id, :secret_access_key, :session_token]

  @type t :: %__MODULE__{
          access_key_id: String.t(),
          secret_access_key: String.t(),
          session_token: String.t() | nil
        }

  @doc """
  The credentials of the provision form's `params` (trimmed; a blank session
  token is none). It does nothing that can fail: anything that is not text is
  taken as blank, and `valid?/1` says whether the pair is complete.
  """
  @spec from_params(map()) :: t()
  def from_params(params) when is_map(params) do
    %__MODULE__{
      access_key_id: params["admin_access_key_id"] |> text() |> key_id_or_blank(),
      secret_access_key: text(params["admin_secret_password"]),
      session_token: params["admin_session_token_password"] |> text() |> blank_to_nil()
    }
  end

  def from_params(_params), do: %__MODULE__{access_key_id: "", secret_access_key: ""}

  defp key_id_or_blank(id), do: if(SetupScript.valid_access_key_id?(id), do: id, else: "")

  @doc """
  Whether the key ID is shaped like one and the secret is there.

  The ID is the one field `inspect/1` shows and the one parameter of the form the
  log filter does not cover, so a secret pasted into the wrong box must not get
  further than this: `from_params/1` drops an ID that is not shaped like one.
  """
  @spec valid?(t()) :: boolean()
  def valid?(%__MODULE__{access_key_id: id, secret_access_key: secret}),
    do: SetupScript.valid_access_key_id?(id) and secret != ""

  @doc """
  Whether the key is a temporary one (its ID starts with `ASIA`: IAM Identity Center,
  STS). Such a key expires on its own and `DeleteAccessKey` cannot remove it, so the
  site neither tries nor claims to.
  """
  @spec temporary?(t()) :: boolean()
  def temporary?(%__MODULE__{access_key_id: id}), do: String.starts_with?(id, "ASIA")

  @doc "The pair (and the token, when there is one) as the options `PhoenixKit.AWS.Request` takes."
  @spec to_opts(t()) :: keyword()
  def to_opts(%__MODULE__{} = credentials) do
    [
      access_key_id: credentials.access_key_id,
      secret_access_key: credentials.secret_access_key
    ] ++ if(credentials.session_token, do: [security_token: credentials.session_token], else: [])
  end

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_value), do: ""

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text
end
