defmodule PhoenixKit.ObanUniqueStatesTest do
  @moduledoc """
  Every unique Oban worker of the kit lists its states, without `suspended`.

  Oban 2.24's default states include `suspended`, a state an Oban schema older
  than version 14 does not have (`PhoenixKit.ObanSchema`): the insert of such a
  job fails there. A group of states (`:incomplete`) and `Oban.Job.states()`
  include it too, so the states are written out.
  """

  use ExUnit.Case, async: true

  defp unique_workers do
    {:ok, modules} = :application.get_key(:phoenix_kit, :modules)

    for module <- modules,
        Code.ensure_loaded?(module),
        Oban.Worker in Keyword.get(module.module_info(:attributes), :behaviour, []),
        unique = module.__opts__()[:unique],
        do: {module, unique}
  end

  test "no unique worker names a state an older Oban schema does not have" do
    workers = unique_workers()

    # The scan has something to say only while it finds the workers.
    assert length(workers) >= 15

    offenders =
      for {module, unique} <- workers,
          states = unique[:states],
          not is_list(states) or :suspended in states,
          do: module

    assert offenders == []
  end
end
