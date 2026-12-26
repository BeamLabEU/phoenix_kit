defmodule PhoenixKitWeb.Live.Settings.SendProfileForm do
  @moduledoc """
  Create/edit form for a send profile — under the "Emails Bulk" settings
  page (`/admin/settings/emails-bulk/new` and
  `/admin/settings/emails-bulk/:uuid/edit`).
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Email.ProviderOptions
  alias PhoenixKit.Email.SendProfile
  alias PhoenixKit.Email.SendProfiles
  alias PhoenixKit.Integrations
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.PageHeading

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:send_profile, nil)
      |> assign(:page_section, gettext("Settings"))
      |> assign(:page_section_path, Routes.path("/admin/settings"))
      |> assign(:page_crumbs, [
        %{label: gettext("Emails Bulk"), path: Routes.path("/admin/settings/emails-bulk")}
      ])
      |> assign(:project_title, Settings.get_project_title())
      |> assign(:current_path, get_current_path(socket.assigns.current_locale_base))
      |> assign(:connections_by_provider, load_connections())

    {:ok, socket}
  end

  def handle_params(%{"uuid" => uuid}, _url, socket) do
    send_profile = SendProfiles.get_send_profile!(uuid)

    {:noreply,
     socket
     |> PageHeading.assign_edit(send_profile.name)
     |> assign(:page_subtitle, gettext("Edit send profile settings"))
     |> assign(:send_profile, send_profile)
     |> assign_form(SendProfile.changeset(send_profile, %{}))}
  rescue
    Ecto.NoResultsError ->
      {:noreply,
       socket
       |> put_flash(:error, gettext("Send profile not found"))
       |> push_navigate(to: Routes.path("/admin/settings/emails-bulk"))}
  end

  def handle_params(_params, _url, socket) do
    {:noreply,
     socket
     |> assign(:page_title, gettext("New send profile"))
     |> assign(:page_heading, nil)
     |> assign(:page_subtitle, gettext("Create a new send profile"))
     |> assign(:send_profile, nil)
     |> assign_form(SendProfile.changeset(%SendProfile{}, %{}))}
  end

  def handle_event("validate", %{"send_profile" => params}, socket) do
    params = normalize_params(params, socket.assigns.connections_by_provider)
    target = socket.assigns.send_profile || %SendProfile{}
    changeset = SendProfile.changeset(target, params) |> Map.put(:action, :validate)
    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"send_profile" => params}, socket) do
    # Against the connections as they are now, so one added after mount resolves.
    socket = assign(socket, :connections_by_provider, load_connections())
    params = normalize_params(params, socket.assigns.connections_by_provider)

    result =
      case socket.assigns.send_profile do
        nil -> SendProfiles.create_send_profile(params)
        send_profile -> SendProfiles.update_send_profile(send_profile, params)
      end

    case result do
      {:ok, _send_profile} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Send profile saved successfully"))
         |> push_navigate(to: Routes.path("/admin/settings/emails-bulk"))}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  # --- Private ---

  # Which per-provider fields to render follows the provider the changeset
  # resolved to, so the form can't offer a setting the chosen provider (and
  # therefore its Swoosh adapter) doesn't understand.
  defp assign_form(socket, changeset) do
    provider_kind = Ecto.Changeset.get_field(changeset, :provider_kind)

    socket
    |> assign(:form, to_form(changeset))
    |> assign(:provider_kind, provider_kind)
    |> assign(:provider_fields, ProviderOptions.fields_for(provider_kind))
    |> assign(:advanced, Ecto.Changeset.get_field(changeset, :advanced) || %{})
  end

  # Every email provider the Integrations registry knows about — not a
  # hardcoded three — so a newly registered sender shows up here on its own.
  defp load_connections do
    Map.new(SendProfile.valid_provider_kinds(), fn provider ->
      {provider, Integrations.list_connections(provider)}
    end)
  end

  defp normalize_params(params, connections_by_provider) do
    params
    |> resolve_provider_kind(connections_by_provider)
    # A provider with no settings of its own (SMTP) renders no inputs, so the
    # key is simply absent. Default it to empty rather than leaving it out:
    # that makes the schema re-cast `advanced` on every save, which is what
    # prunes a stale SES configuration set after a profile is repointed at
    # an SMTP connection.
    |> Map.put_new("advanced", %{})
  end

  # The form only exposes an integration picker (grouped by provider) —
  # provider_kind isn't a separate field the admin fills in. Derive it
  # server-side from which provider group the chosen connection belongs
  # to, so it can never drift from the integration it's paired with.
  defp resolve_provider_kind(%{"integration_uuid" => uuid} = params, connections_by_provider)
       when is_binary(uuid) and uuid != "" do
    case find_provider(uuid, connections_by_provider) do
      # Not one of the connections this form offers: the posted provider is
      # not trusted either, and the changeset refuses the profile.
      nil -> Map.delete(params, "provider_kind")
      provider -> Map.put(params, "provider_kind", provider)
    end
  end

  defp resolve_provider_kind(params, _connections_by_provider), do: params

  defp find_provider(uuid, connections_by_provider) do
    Enum.find_value(connections_by_provider, fn {provider, connections} ->
      if Enum.any?(connections, &(&1.uuid == uuid)), do: provider
    end)
  end

  # Human-readable optgroup label for the integration picker — sourced
  # from the provider registry so it stays in sync with whatever name
  # Integrations registers the provider under, rather than duplicating it.
  defp provider_label(provider_key) do
    case Enum.find(Integrations.list_providers(), &(&1.key == provider_key)) do
      %{name: name} -> name
      _ -> provider_key
    end
  end

  # Builds the `<.select>` grouped-options list for the integration picker —
  # one optgroup per provider with at least one connection, skipping empty
  # provider groups the same way the old raw <optgroup> loop did.
  defp integration_select_options(connections_by_provider) do
    connections_by_provider
    |> Enum.reject(fn {_provider, connections} -> connections == [] end)
    |> Enum.map(fn {provider, connections} ->
      {provider_label(provider), Enum.map(connections, &{&1.name, &1.uuid})}
    end)
  end

  defp get_current_path(locale) do
    Routes.path("/admin/settings/emails-bulk", locale: locale)
  end
end
