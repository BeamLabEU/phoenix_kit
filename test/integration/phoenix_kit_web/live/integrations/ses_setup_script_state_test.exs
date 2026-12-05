defmodule PhoenixKitWeb.Live.Integrations.SESSetupScriptStateTest do
  @moduledoc """
  The Amazon SES panel reads the project title (the resource names of the
  policies come from it) once per evaluation, not once for the script, once for
  the swap command and once for each by-hand policy.
  """
  use PhoenixKitWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias PhoenixKit.Integrations.Providers
  alias PhoenixKitWeb.Components.Core.IntegrationsUI
  alias PhoenixKitWeb.Live.Integrations.SESSetupScriptState

  # The parameters of every settings query `fun` runs in this process.
  defp settings_reads(fun) do
    test_pid = self()
    handler = "ses-state-reads-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:phoenix_kit, :test, :repo, :query],
      fn _event, _measurements, %{source: source, params: params}, _config ->
        if self() == test_pid and source == "phoenix_kit_settings",
          do: send(test_pid, {:settings_read, params})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler)
    end

    drain([])
  end

  defp drain(acc) do
    receive do
      {:settings_read, params} -> drain([params | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp title_reads(fun), do: fun |> settings_reads() |> Enum.count(&("project_title" in &1))

  defp panel(scope, region) do
    provider = Providers.get("aws_ses")

    attrs =
      SESSetupScriptState.instructions_attrs(provider, scope, region, "Main", nil, nil)

    render_component(
      &IntegrationsUI.setup_instructions/1,
      [provider: provider, scope: scope, region: region] ++ attrs
    )
  end

  test "a system panel (script, swap command, setup and running policy) reads the title once" do
    assert title_reads(fn -> panel(:system, "eu-north-1") end) == 1
  end

  test "the same without a region (no script, the policies with the placeholder)" do
    assert title_reads(fn -> panel(:system, nil) end) == 1
  end

  test "a personal panel needs no names and reads nothing" do
    assert title_reads(fn -> panel(:personal, nil) end) == 0
  end

  test "the names are the ones of the title, and only a system connection has them" do
    provider = Providers.get("aws_ses")

    system =
      SESSetupScriptState.instructions_attrs(provider, :system, "eu-north-1", "x", nil, nil)

    personal = SESSetupScriptState.instructions_attrs(provider, :personal, nil, "x", nil, nil)

    assert %{queue: _, dlq: _, topic: _, configuration_set: _} = system[:names]
    assert personal[:names] == nil
    assert system[:script] =~ system[:names].queue
  end
end
