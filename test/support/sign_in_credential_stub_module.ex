defmodule PhoenixKit.Test.SignInCredentialStubModule do
  @moduledoc """
  A stand-in feature module that holds its own ways into accounts, for the tests of
  `c:PhoenixKit.Module.sign_in_credentials/2`. Registered with `PhoenixKit.ModuleRegistry`
  by the test.

  What it holds lives in the process dictionary of the test, so an account nobody set up
  holds nothing. It is disabled on purpose: core asks disabled modules too.
  """

  def module_key, do: "sign_in_credential_stub"
  def module_name, do: "Sign-in credential stub"
  def enabled?, do: false

  @doc """
  Gives `user_uuid` `count` ways in. `behaviour`: `:ends` them when asked, `:keeps` them,
  `:raises`, or answers `:nonsense`.
  """
  def hold(user_uuid, count, behaviour \\ :ends),
    do: Process.put({__MODULE__, user_uuid}, {count, behaviour})

  def held(user_uuid), do: elem(state(user_uuid), 0)

  def sign_in_credentials(user_uuid, action) do
    send(self(), {:sign_in_credentials, action, user_uuid})

    case {state(user_uuid), action} do
      {{_, :raises}, _} -> raise "the module's store is gone"
      {{_, :nonsense}, _} -> :ok
      {{count, _}, :count} -> count
      {{_, :keeps}, :end} -> 0
      {{count, :ends}, :end} -> with(_ <- hold(user_uuid, 0), do: count)
    end
  end

  defp state(user_uuid), do: Process.get({__MODULE__, user_uuid}, {0, :ends})
end
