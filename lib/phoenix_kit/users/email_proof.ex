defmodule PhoenixKit.Users.EmailProof do
  @moduledoc """
  The record that the holder of an account proved its email address:
  `users.email_proof`, `%{"email" => …, "method" => …, "at" => …}`.

  `confirmed_at` does not say this. An administrator sets it
  (`Auth.admin_confirm_user/1`, the confirmation toggle), and it stays when an
  operator rewrites the address. The proof names the address it was made for, so
  after such a rewrite it no longer matches the account.

  Read it through `PhoenixKit.Users.Auth.email_proof/1` and
  `PhoenixKit.Users.Auth.email_proven?/2`. It is written by core's sign-in and
  confirmation paths only; no public changeset casts the column.

  ## Methods

  | Method | Written by |
  |---|---|
  | `"magic_link"` | a magic-link sign-in |
  | `"magic_link_registration"` | completing a registration from the emailed link |
  | `"oauth"` | an OAuth sign-in whose provider asserts it verified the account's address |
  | `"external_proof"` | `Auth.confirm_user_from_external_proof/2` with no `:method` |
  | `"email_change"` | the link that changes the account's email, for the new address |
  | `"email_link"` | the confirmation link (`Auth.confirm_user/1`) |

  `"email_link"` is **not** accepted unless a caller asks for it. The link
  confirms an account a stranger may have registered with someone else's address
  and a password of their own, and it leaves that password in place.

  ## What a proof does not say

  It says that the holder of the address acted at that time, not that nobody else
  can sign in to the account. A later magic-link sign-in of an account confirmed
  by `"email_link"` records a `"magic_link"` proof and keeps the password set at
  registration.
  """

  import Ecto.Query, warn: false

  require Logger

  alias PhoenixKit.Admin.Events
  alias PhoenixKit.RepoHelper, as: Repo
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @methods ~w(magic_link magic_link_registration oauth external_proof email_change email_link)
  @default_methods @methods -- ["email_link"]

  @type t :: %{email: String.t(), method: String.t(), at: DateTime.t()}

  @doc "The methods core writes."
  @spec methods() :: [String.t()]
  def methods, do: @methods

  @doc "The stored proof of `user`, or `nil`. It may name an address the account no longer has."
  @spec get(User.t()) :: t() | nil
  def get(%User{email_proof: %{"email" => email, "method" => method, "at" => at}})
      when is_binary(email) and is_binary(method) and is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _offset} -> %{email: email, method: method, at: at}
      {:error, _reason} -> nil
    end
  end

  def get(%User{}), do: nil

  @doc "See `PhoenixKit.Users.Auth.email_proven?/2`."
  @spec proven?(User.t(), keyword()) :: boolean()
  def proven?(%User{} = user, opts \\ []) do
    methods = Keyword.get(opts, :methods, @default_methods)
    after_time = Keyword.get(opts, :after)
    before_time = Keyword.get(opts, :before)

    case get(user) do
      nil ->
        false

      proof ->
        same_address?(proof.email, user.email) and proof.method in methods and
          (is_nil(after_time) or DateTime.compare(proof.at, after_time) == :gt) and
          (is_nil(before_time) or DateTime.compare(proof.at, before_time) == :lt)
    end
  end

  @doc false
  # The stored value of a proof of `email` made now.
  def new(email, method) when is_binary(email) and is_binary(method) do
    %{
      "email" => String.downcase(email),
      "method" => method,
      "at" => DateTime.to_iso8601(UtilsDate.utc_now())
    }
  end

  @doc false
  # Adds a proof to the changeset that confirms the account; `nil` adds nothing.
  def put(changeset, nil), do: changeset
  def put(changeset, proof), do: Ecto.Changeset.put_change(changeset, :email_proof, proof)

  @doc false
  # A fresh proof for an account that needs no other change. It is written only while the
  # row still has the proven address (so a stale struct cannot replace a newer address's
  # proof) and is confirmed, and never for an account that does not sign in. Never fails
  # the sign-in it is part of: an error is logged and the account keeps the proof it had.
  def record(%User{} = user, method) when is_binary(method) do
    proof = new(user.email, method)

    query =
      from(u in User,
        where: u.uuid == ^user.uuid and u.email == ^user.email,
        where: not is_nil(u.confirmed_at),
        where: u.api_only == false and u.managed_by_members == false,
        update: [set: [email_proof: ^proof]]
      )

    case Repo.update_all(query, []) do
      {1, _} ->
        user = %{user | email_proof: proof}
        announce(user)
        user

      {0, _} ->
        user
    end
  rescue
    error -> record_failed(user, error.__struct__)
  catch
    :exit, _reason -> record_failed(user, :exit)
  end

  defp record_failed(user, kind) do
    Logger.warning(
      "PhoenixKit: could not record the email proof of user #{user.uuid} (#{inspect(kind)})"
    )

    user
  end

  @doc false
  # `{:email_proven, user, %{method: …, at: …}}` on the users topic.
  def announce(%User{} = user) do
    case get(user) do
      nil -> :ok
      proof -> Events.broadcast_email_proven(user, Map.take(proof, [:method, :at]))
    end
  end

  # `to_string/1`: a bare struct with no email matches nothing.
  defp same_address?(proven, current),
    do: String.downcase(proven) == String.downcase(to_string(current))
end
