defmodule PhoenixKit.DependencyRequirementsTest do
  @moduledoc """
  Rules for `mix.exs` that only a host application would notice when broken.
  """
  use ExUnit.Case, async: true

  # 3.14.0 named it `optional: true`. That made `mix deps.get` fail in every host with
  # credo as a dev/test dependency and no jason line of its own: Mix reported a diverged
  # `:only` option. The packages that need Jason bring it themselves.
  test "core does not name jason" do
    names = Enum.map(Mix.Project.config()[:deps], &elem(&1, 0))

    assert :phoenix in names
    refute :jason in names
  end
end
