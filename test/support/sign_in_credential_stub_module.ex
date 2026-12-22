defmodule PhoenixKit.Test.SignInCredentialStubModule do
  @moduledoc """
  A stand-in feature module that holds its own ways into accounts, for the tests of
  `c:PhoenixKit.Module.sign_in_credentials/2`. Registered with `PhoenixKit.ModuleRegistry`
  by the test.

  Core calls the hook in a task of its own, so what it holds lives in `:persistent_term`
  (an account nobody set up holds nothing) and each call reports itself to the process that
  started it (the first of `$callers`) with a message. It is disabled on purpose: core asks
  disabled modules too.
  """

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.Test.Repo

  def module_key, do: "sign_in_credential_stub"
  def module_name, do: "Sign-in credential stub"
  def enabled?, do: false

  @doc """
  Gives `user_uuid` `count` ways in. `behaviour`:

    * `:ends` - ends them when asked;
    * `:keeps` - does not;
    * `:adds_late` - ends them, and one more appears after the first count, as if a
      session still alive had added it;
    * `:fails_late` - ends them, and every count after the first raises;
    * `:raises`, `:nonsense`, `:hangs` - fails every call that way;
    * `:database_error` - fails every call with a failing query on a connection of its own;
    * `{:meanwhile, fun}` - runs `fun` when asked to end, then ends them: something that
      happens after core has looked and before it rotates.
  """
  def hold(user_uuid, count, behaviour \\ :ends),
    do: put(user_uuid, %{count: count, behaviour: behaviour, counted: 0})

  def held(user_uuid), do: state(user_uuid).count

  def sign_in_credentials(user_uuid, action) do
    send(caller(), {:sign_in_credentials, action, user_uuid, self()})
    answer(state(user_uuid), action, user_uuid)
  end

  defp answer(%{behaviour: :raises}, _action, _uuid), do: raise("the module's store is gone")
  defp answer(%{behaviour: :nonsense}, _action, _uuid), do: :ok
  defp answer(%{behaviour: :hangs}, _action, _uuid), do: Process.sleep(:infinity)

  # Under the SQL sandbox a task shares its caller's connection; a connection of its own is
  # what the task has outside it. Run in the caller's process instead, this query would
  # abort the caller's transaction.
  defp answer(%{behaviour: :database_error}, _action, _uuid) do
    _ = Sandbox.checkout(Repo)
    Repo.query!("SELECT 1 / 0")
  end

  defp answer(%{behaviour: :keeps}, :end, _uuid), do: 0

  defp answer(%{behaviour: {:meanwhile, fun}} = state, :end, uuid) do
    fun.()
    answer(%{state | behaviour: :ends}, :end, uuid)
  end

  defp answer(state, :end, uuid) do
    put(uuid, %{state | count: 0})
    state.count
  end

  defp answer(%{behaviour: :fails_late, counted: counted}, :count, _uuid) when counted > 0,
    do: raise("the module's store is gone")

  defp answer(state, :count, uuid) do
    added = if state.behaviour == :adds_late and state.counted > 0, do: 1, else: 0
    put(uuid, %{state | counted: state.counted + 1})
    state.count + added
  end

  defp state(user_uuid),
    do: :persistent_term.get({__MODULE__, user_uuid}, %{count: 0, behaviour: :ends, counted: 0})

  defp put(user_uuid, state), do: :persistent_term.put({__MODULE__, user_uuid}, state)

  defp caller, do: List.first(Process.get(:"$callers", [])) || self()
end
