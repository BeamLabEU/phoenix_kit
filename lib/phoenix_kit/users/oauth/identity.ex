defmodule PhoenixKit.Users.OAuth.Identity do
  @moduledoc """
  What a sign-in provider says about a person, as PhoenixKit takes it.

  The provider's name is not in it: core sets it from the address of the request. Core checks the
  whole struct (`validate/1`) before it mails or writes anything, because the confirmation mail
  of a new account leaves before the provider link is written, and a late refusal cannot recall it.

  | Field | Value |
  |---|---|
  | `provider_uid` | the provider's permanent id of the person, a non-empty string. Stored links are found by it |
  | `email`, `first_name`, `last_name`, `image`, `access_token`, `refresh_token` | string or `nil` |
  | `token_expires_at` | `DateTime` or `nil` |
  | `raw` | map stored with the link, ready for JSON (an `OAuth2.AccessToken` in it is turned into a map). Nothing is decided from it |
  | `email_verified` | the provider confirmed the address |
  | `vouches_for_address` | what it confirmed is this address, not the account as a whole |

  The two flags count only when they are `true`.
  """

  @derive {Inspect, except: [:email, :access_token, :refresh_token, :raw]}
  defstruct [
    :provider_uid,
    :email,
    :first_name,
    :last_name,
    :image,
    :access_token,
    :refresh_token,
    :token_expires_at,
    raw: %{},
    email_verified: false,
    vouches_for_address: false
  ]

  @type t :: %__MODULE__{
          provider_uid: String.t(),
          email: String.t() | nil,
          first_name: String.t() | nil,
          last_name: String.t() | nil,
          image: String.t() | nil,
          access_token: String.t() | nil,
          refresh_token: String.t() | nil,
          token_expires_at: DateTime.t() | nil,
          raw: map(),
          email_verified: boolean(),
          vouches_for_address: boolean()
        }

  # The `varchar` columns of the link table count characters, not graphemes.
  @column_limit 255

  @doc """
  Whether every field can be stored. Answers the first that cannot, with its name and what is
  wrong with it as a changeset error, never with its value.
  """
  @spec validate(t()) :: :ok | {:error, atom(), {String.t(), keyword()}}
  def validate(%__MODULE__{} = identity) do
    first_problem(
      provider_uid: uid_problem(identity.provider_uid),
      email: column_problem(identity.email),
      first_name: text_problem(identity.first_name),
      last_name: text_problem(identity.last_name),
      image: text_problem(identity.image),
      access_token: text_problem(identity.access_token),
      refresh_token: text_problem(identity.refresh_token),
      token_expires_at: time_problem(identity.token_expires_at),
      raw: raw_problem(identity.raw)
    )
  end

  @doc false
  # `raw` as the link row keeps it: the token struct of `oauth2` becomes a plain map.
  def stored_raw(nil), do: %{}

  def stored_raw(raw) when is_map(raw),
    do: Map.new(raw, fn {key, value} -> {key, stored_value(value)} end)

  def stored_raw(raw), do: raw

  defp stored_value(%{__struct__: OAuth2.AccessToken} = token),
    do: Map.take(token, [:access_token, :refresh_token, :expires_at, :token_type, :other_params])

  defp stored_value(value), do: value

  defp first_problem(problems) do
    case Enum.find(problems, fn {_field, problem} -> problem end) do
      nil -> :ok
      {field, problem} -> {:error, field, problem}
    end
  end

  # The two a browser sign-in could reach are worded as the link row's changeset words them.
  @blank {"can't be blank", [validation: :required]}

  defp uid_problem(nil), do: @blank

  defp uid_problem(uid) do
    column_problem(uid) || if(String.trim(uid) == "", do: @blank)
  end

  defp column_problem(value) do
    text_problem(value) ||
      if(is_binary(value) and length(String.to_charlist(value)) > @column_limit,
        do:
          {"should be at most %{count} character(s)",
           [count: @column_limit, validation: :length, kind: :max, type: :string]}
      )
  end

  @invalid {"is invalid", []}

  # Postgres takes neither invalid UTF-8 nor a NUL byte.
  defp text_problem(nil), do: nil

  defp text_problem(value) do
    if !(is_binary(value) and String.valid?(value) and not String.contains?(value, <<0>>)),
      do: @invalid
  end

  defp time_problem(nil), do: nil
  defp time_problem(%DateTime{}), do: nil
  defp time_problem(_value), do: @invalid

  defp raw_problem(raw) do
    if !(is_map(raw) and not is_struct(raw) and storable_json?(stored_raw(raw))),
      do: @invalid
  end

  # JSON can carry a NUL, `jsonb` cannot: look for the escape that is not itself escaped.
  defp storable_json?(term) do
    case Jason.encode(term) do
      {:ok, json} -> not Regex.match?(~r/(?<!\\)(?:\\\\)*\\u0000/, json)
      {:error, _} -> false
    end
  rescue
    # A key that is no `String.Chars` is raised, not returned.
    Protocol.UndefinedError -> false
  end
end
