defmodule PhoenixKit.Integrations.ResourceLinks do
  @moduledoc """
  Resolves `"integration"` resources to their edit page for deep-linking.

  An activity logged against an integration (`resource_type: "integration"`,
  `resource_uuid:` the storage row's uuid) resolves to the connection's edit
  page (`/admin/settings/integrations/:uuid`), titled `provider / name`.

  Registered as the `"integration"` handler by `PhoenixKit.ResourceLinks`
  (gated on this module being loaded). Mirrors
  `PhoenixKit.Users.CommentResources` — implements the same
  `resolve_comment_resources/1` contract and returns a **raw** phoenix_kit path
  (`Routes.path/1` is applied once at render).
  """

  import Ecto.Query

  alias PhoenixKit.Integrations
  alias PhoenixKit.Mentions
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Users.Auth.Scope

  @spec resolve_comment_resources([binary()]) :: %{binary() => map()}
  def resolve_comment_resources(resource_uuids) when is_list(resource_uuids) do
    resource_uuids
    |> Enum.uniq()
    |> Enum.reduce(%{}, fn uuid, acc ->
      case info_for(uuid) do
        nil -> acc
        info -> Map.put(acc, uuid, info)
      end
    end)
  rescue
    _ -> %{}
  end

  @doc """
  Of `integration_uuids`, the connections whose edit page the person
  `opts[:user_uuid]` may open: site connections, for a holder of
  `integrations_system` (the page loads only `:system` rows). Core's mention
  check asks before it tells someone they were mentioned in a comment on a
  connection, and before it quotes it.
  """
  @spec visible_resource_uuids([binary()], keyword()) :: [binary()]
  def visible_resource_uuids(integration_uuids, opts) when is_list(integration_uuids) do
    ids =
      integration_uuids
      |> Enum.filter(&(is_binary(&1) and match?({:ok, _}, Ecto.UUID.cast(&1))))
      |> Enum.uniq()

    with [_ | _] <- ids,
         {:ok, scope} <- Mentions.viewer_scope(opts),
         true <- Scope.has_module_access?(scope, "integrations_system") do
      from(s in Setting,
        where: s.uuid in ^ids and s.module == "integrations",
        select: {s.uuid, s.value_json}
      )
      |> RepoHelper.all()
      |> Enum.filter(fn {_uuid, data} -> system_row?(data) end)
      |> Enum.map(fn {uuid, _data} -> to_string(uuid) end)
    else
      _ -> []
    end
  end

  defp system_row?(%{} = data) do
    case Map.get(data, "owner_uuid") do
      uuid when is_binary(uuid) -> not match?({:ok, _}, Ecto.UUID.cast(uuid))
      _ -> true
    end
  end

  defp system_row?(_), do: false

  # Raw path — the caller applies Routes.path/1 (prefix + locale) at render.
  # The title lookup is best-effort: a transient settings error falls back to a
  # generic label rather than dropping the (still-valid) deep-link.
  defp info_for(uuid) when is_binary(uuid) and uuid != "" do
    %{title: title_for(uuid), path: "/admin/settings/integrations/#{uuid}"}
  end

  defp info_for(_), do: nil

  defp title_for(uuid) do
    case Integrations.get_integration_by_uuid(uuid) do
      {:ok, %{provider: provider, name: name}} -> connection_title(provider, name)
      _ -> "Integration"
    end
  rescue
    _ -> "Integration"
  end

  defp connection_title(provider, name) do
    case {to_string(provider), to_string(name)} do
      {"", ""} -> "Integration"
      {p, ""} -> p
      {"", n} -> n
      {p, n} -> "#{p} / #{n}"
    end
  end
end
