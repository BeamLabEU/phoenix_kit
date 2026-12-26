defmodule PhoenixKitWeb.Live.Settings.SendProfiles do
  @moduledoc """
  "Emails Bulk" send profiles list page (`/admin/settings/emails-bulk`) — a
  top-level Settings tab, sibling of "Emails Transactional"
  (`/admin/settings/email-sending`), not nested under it.

  Each send profile references an Integrations connection and carries
  per-account send parameters (sender identity, rate limits, provider
  "advanced" options). At most one profile may be the service-wide default.
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  # Imported per-LiveView rather than from `PhoenixKitWeb, :live_view`: a host
  # app that defines its own `row_link/1` would get an ambiguous import the
  # moment core wired this one in project-wide.
  import PhoenixKitWeb.Components.Core.RowLink, only: [row_link: 1]

  alias PhoenixKit.Email.SendProfiles
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, gettext("Emails Bulk"))
      |> assign(
        :page_subtitle,
        gettext(
          "Service-wide default profile used by newsletter broadcasts. Transactional mail (auth, notifications) is routed by the Default Transactional Integration on the Emails Transactional page."
        )
      )
      |> assign(:page_section, gettext("Settings"))
      |> assign(:page_section_path, Routes.path("/admin/settings"))
      |> assign(:project_title, Settings.get_project_title())
      |> assign(:current_path, get_current_path(socket.assigns.current_locale_base))
      |> assign(:send_profiles, [])

    {:ok, socket}
  end

  def handle_params(_params, _url, socket) do
    {:noreply, assign(socket, :send_profiles, SendProfiles.list_send_profiles())}
  end

  def handle_event("make_default", %{"uuid" => uuid}, socket) do
    case fetch_send_profile(uuid) do
      nil -> {:noreply, profile_gone(socket)}
      send_profile -> make_default(socket, send_profile)
    end
  end

  def handle_event("delete_send_profile", %{"uuid" => uuid}, socket) do
    case fetch_send_profile(uuid) do
      nil -> {:noreply, profile_gone(socket)}
      send_profile -> handle_delete(socket, send_profile)
    end
  end

  # The uuid is the client's: a profile deleted in another tab, or a value
  # that is not a uuid, is "not found" rather than a crash.
  defp fetch_send_profile(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> SendProfiles.get_send_profile(uuid)
      :error -> nil
    end
  end

  defp profile_gone(socket) do
    socket
    |> put_flash(:error, gettext("Send profile not found"))
    |> assign(:send_profiles, SendProfiles.list_send_profiles())
  end

  defp make_default(socket, send_profile) do
    case SendProfiles.set_default_send_profile(send_profile) do
      {:ok, _updated} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Default send profile updated"))
         |> assign(:send_profiles, SendProfiles.list_send_profiles())}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Could not set default send profile"))}
    end
  end

  defp handle_delete(socket, send_profile) do
    case SendProfiles.delete_send_profile(send_profile) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Send profile deleted"))
         |> assign(:send_profiles, SendProfiles.list_send_profiles())}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Cannot delete send profile"))}
    end
  end

  # Card-view field rows for `<.table_default toggleable>` — mirrors the
  # table columns (name/actions are handled by card_header/card_actions).
  defp send_profile_card_fields(send_profile) do
    [
      %{label: gettext("Provider"), value: send_profile.provider_kind},
      %{
        label: gettext("From"),
        value: send_profile.from_name || send_profile.from_email || "-"
      },
      %{
        label: gettext("Rate"),
        value:
          if(send_profile.rate_per_hour,
            do: gettext("%{count}/hr", count: send_profile.rate_per_hour),
            else: "-"
          )
      },
      %{
        label: gettext("Status"),
        value: enabled_badge(%{enabled: send_profile.enabled, size: :sm, class: ""})
      }
    ]
  end

  defp get_current_path(locale) do
    Routes.path("/admin/settings/emails-bulk", locale: locale)
  end
end
