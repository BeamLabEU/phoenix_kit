defmodule PhoenixKitWeb.OwnRouterRecompileTest do
  @moduledoc """
  Core's own router leaves the host's `extra_live_session_on_mount` hooks out (they
  may live in modules that compile after core), so its `__mix_recompile__?/0` must
  not compare the `[]` it compiled in with the configured hooks: with the option set
  it answered "stale" on every check, and a host with core as a path dep recompiled
  core's router on every compile.
  """
  # Swaps `:extra_live_session_on_mount` in the application env.
  use ExUnit.Case, async: false

  setup do
    previous = Application.fetch_env(:phoenix_kit, :extra_live_session_on_mount)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :extra_live_session_on_mount, value)
        :error -> Application.delete_env(:phoenix_kit, :extra_live_session_on_mount)
      end
    end)

    :ok
  end

  test "a host's extra on_mount hooks do not make core's router stale" do
    Application.delete_env(:phoenix_kit, :extra_live_session_on_mount)
    before = PhoenixKitWeb.Router.__mix_recompile__?()

    Application.put_env(:phoenix_kit, :extra_live_session_on_mount, [Some.Host.Hook])

    assert PhoenixKitWeb.Router.__mix_recompile__?() == before
    # Not vacuous: the router is current to begin with.
    refute before
  end
end
