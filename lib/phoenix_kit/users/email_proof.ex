defmodule PhoenixKit.Users.EmailProof do
  @moduledoc """
  The record that the holder of an account proved its email address:
  `users.email_proof`,
  `%{"email" => …, "method" => …, "at" => …, "exclusive" => …}`.

  `confirmed_at` does not say this. An administrator sets it
  (`Auth.admin_confirm_user/1`, the confirmation toggle). The proof names the
  address it was made for and is cleared when the account's address changes or
  the account is unconfirmed.

  Read it through `PhoenixKit.Users.Auth.email_proof/1` and
  `PhoenixKit.Users.Auth.email_proven?/2`. It is written by core's sign-in and
  confirmation paths only; no public changeset casts the column. The guide for
  host applications and modules is `guides/email-proof.md`.

  ## Methods

  | Method | Written by |
  |---|---|
  | `"magic_link"` | a magic-link sign-in |
  | `"magic_link_registration"` | completing a registration from the emailed link |
  | `"oauth"` | an OAuth sign-in whose provider asserts it verified the account's address |
  | `"external_proof"` | `Auth.confirm_user_from_external_proof/2` with no `:method` |
  | `"email_change"` | the link that changes the account's email, for the new address |
  | `"password_reset"` | the mailed password reset |
  | `"email_link"` | the confirmation link (`Auth.confirm_user/1`) |

  `"email_link"` is **not** accepted unless a caller asks for it.

  ## `exclusive`

  A proof says that the holder of the address acted. It does not say that nobody
  else can sign in: an account may have been registered by a stranger with
  someone else's address and a password of their own, and confirmed later by the
  emailed link or by an administrator. `"exclusive"` answers that second
  question. It is true only when nobody but the holder had a way in once the act
  was done:

    * an unconfirmed account confirmed by an external proof (magic link, OAuth):
      every way in is ended first. A key made on Settings -> API in the account's
      own name is kept, and while one is live the mark is not set;
    * `Auth.confirm_user_from_external_proof(user, reset_credentials: true)` on a
      confirmed account: the same;
    * a magic-link registration and a new OAuth account: the holder made them;
    * a mailed password reset that leaves no passkey, linked provider account,
      API key, connection or module's way in behind.

  Every other proof inherits it from the proof the account already has, and only
  when that one is exclusive: a later sign-in from an exclusive proof of the same
  address, an email change from an exclusive proof of the address being left.

  An OAuth sign-in that links a new provider account to an existing one without the
  provider vouching for the address (Facebook, or `oauth_require_verified_email` off)
  takes the mark off: whoever holds that provider account can sign in from then on.
  So does a password set by somebody else (`Auth.admin_update_user_password/3`): they
  know it.

  `email_proven?/2` requires it unless told `exclusive: false`.
  `Auth.reset_credentials_blockers/1` says ahead of a `reset_credentials: true`
  what would keep it from being set.

  ## A new way to sign in

  Whatever can sign a person in must be ended by the rotation and counted by the
  reset, or an exclusive proof stops being true: core's own in
  `PhoenixKit.Users.Auth` (`close_other_ways_in/2` and `no_other_way_in?/2`), a
  module's through `c:PhoenixKit.Module.sign_in_credentials/2`. What the
  rotation keeps of it is also named by `Auth.reset_credentials_blockers/1`.
  """

  import Ecto.Query, warn: false

  require Logger

  alias PhoenixKit.Admin.Events
  alias PhoenixKit.RepoHelper, as: Repo
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @methods ~w(magic_link magic_link_registration oauth external_proof email_change
              password_reset email_link)
  @default_methods @methods -- ["email_link"]

  @type t :: %{email: String.t(), method: String.t(), at: DateTime.t(), exclusive: boolean()}

  @doc "The methods core writes."
  @spec methods() :: [String.t()]
  def methods, do: @methods

  @doc "The stored proof of `user`, or `nil`."
  @spec get(User.t()) :: t() | nil
  def get(%User{email_proof: %{"email" => email, "method" => method, "at" => at} = stored})
      when is_binary(email) and is_binary(method) and is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _offset} ->
        %{email: email, method: method, at: at, exclusive: stored["exclusive"] == true}

      {:error, _reason} ->
        nil
    end
  end

  def get(%User{}), do: nil

  @doc "See `PhoenixKit.Users.Auth.email_proven?/2`."
  @spec proven?(User.t(), keyword()) :: boolean()
  def proven?(%User{} = user, opts \\ []) do
    # A misspelled option would otherwise widen what is accepted.
    opts = Keyword.validate!(opts, [:methods, :after, :before, :exclusive])
    methods = Keyword.get(opts, :methods, @default_methods)
    after_time = Keyword.get(opts, :after)
    before_time = Keyword.get(opts, :before)
    exclusive_required? = Keyword.get(opts, :exclusive, true) != false

    case current(user) do
      nil ->
        false

      proof ->
        not is_nil(user.confirmed_at) and proof.method in methods and
          (proof.exclusive or not exclusive_required?) and
          (is_nil(after_time) or DateTime.compare(proof.at, after_time) == :gt) and
          (is_nil(before_time) or DateTime.compare(proof.at, before_time) == :lt)
    end
  end

  @doc false
  # Whether the account already has a proof of its current address that the default
  # methods accept, confirmed or not and exclusive or not.
  def trusted?(%User{} = user) do
    case current(user) do
      %{method: method} -> method in @default_methods
      nil -> false
    end
  end

  @doc false
  # What a later proof keeps: exclusivity, only from an exclusive proof of the address the
  # account has now. Pass the row as the database has it.
  def inherited_exclusive?(%User{} = user), do: match?(%{exclusive: true}, current(user))

  @doc false
  # The stored value of a proof of `email` made now.
  def new(email, method, exclusive?)
      when is_binary(email) and is_binary(method) and is_boolean(exclusive?) do
    %{
      "email" => String.downcase(email),
      "method" => method,
      "exclusive" => exclusive?,
      "at" => DateTime.to_iso8601(UtilsDate.utc_now())
    }
  end

  @doc false
  # Adds a proof to the changeset of the act that made it; `nil` adds nothing. Forced: the
  # struct the changeset is built on may not show what the row holds.
  def put(changeset, nil), do: changeset
  def put(changeset, proof), do: Ecto.Changeset.force_change(changeset, :email_proof, proof)

  @doc false
  # Whether `user` still has the address `proven` was proven for (case aside).
  def same_address?(proven, %User{email: email}),
    do: String.downcase(to_string(proven)) == String.downcase(to_string(email))

  defp current(%User{} = user) do
    case get(user) do
      %{email: email} = proof -> if same_address?(email, user), do: proof
      nil -> nil
    end
  end

  @doc false
  # A fresh proof for an account that needs no other change. It is written only while the
  # row still has the proven address (so a stale struct cannot replace a newer address's
  # proof) and is confirmed, and never for an account that does not sign in. Exclusivity is
  # read from the row, locked, not from the caller's struct. Never fails the sign-in it is
  # part of: an error is logged and the account keeps the proof it had.
  def record(%User{} = user, method) when is_binary(method) do
    case Repo.transaction(fn -> write(user, method) end) do
      {:ok, {row, proof}} ->
        user = %{user | email_proof: proof}
        log_first_proof(row, method)
        announce(user)
        user

      {:ok, nil} ->
        user

      {:error, _reason} ->
        record_failed(user, :rollback)
    end
  rescue
    error -> record_failed(user, error.__struct__)
  catch
    :exit, _reason -> record_failed(user, :exit)
  end

  @doc false
  # Takes the exclusive mark off the stored proof, for a way in that somebody other than the
  # holder may have just been given. The proof itself stands. Unlike `record/2` it raises on
  # a database error: call it in the transaction that adds the way in, so that neither
  # happens without the other. Returns `user` with the proof as the row now has it.
  def withdraw_exclusive(%User{} = user) do
    case Repo.one(from(u in User, where: u.uuid == ^user.uuid, lock: "FOR NO KEY UPDATE")) do
      %User{email_proof: %{"exclusive" => true} = proof} = row ->
        proof = %{proof | "exclusive" => false}

        Repo.update_all(from(u in User, where: u.uuid == ^row.uuid), set: [email_proof: proof])
        %{user | email_proof: proof}

      %User{email_proof: proof} ->
        %{user | email_proof: proof}

      nil ->
        user
    end
  end

  defp write(user, method) do
    row = Repo.one(from(u in User, where: u.uuid == ^user.uuid, lock: "FOR NO KEY UPDATE"))

    if recordable?(row) and same_address?(user.email, row) do
      proof = new(row.email, method, inherited_exclusive?(row))

      Repo.update_all(from(u in User, where: u.uuid == ^row.uuid),
        set: [email_proof: proof]
      )

      {row, proof}
    end
  end

  defp recordable?(%User{confirmed_at: nil}), do: false
  defp recordable?(%User{api_only: false, managed_by_members: false}), do: true
  defp recordable?(_), do: false

  defp record_failed(user, kind) do
    Logger.warning(
      "PhoenixKit: could not record the email proof of user #{user.uuid} (#{inspect(kind)})"
    )

    user
  end

  @doc false
  # The first trusted proof an already-confirmed account gets is an entry in the activity
  # feed. `before` is the account as it was. No address: the entry outlives it.
  def log_first_proof(%User{} = before, method) do
    if method in @default_methods and not trusted?(before) do
      PhoenixKit.Activity.log(%{
        action: "user.email_proven",
        module: "users",
        mode: "auto",
        actor_uuid: before.uuid,
        resource_type: "user",
        resource_uuid: before.uuid,
        metadata: %{"method" => method, "actor_role" => "user"}
      })
    end

    :ok
  end

  @doc false
  # `{:email_proven, user, %{method: …, at: …}}` on the users topic and the user's own.
  def announce(%User{} = user) do
    case get(user) do
      nil -> :ok
      proof -> Events.broadcast_email_proven(user, Map.take(proof, [:method, :at]))
    end
  end
end
