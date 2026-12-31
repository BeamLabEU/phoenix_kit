defmodule PhoenixKitWeb.Live.Settings do
  @moduledoc """
  Admin settings management LiveView for PhoenixKit.

  Provides interface for managing system-wide settings including timezone, date/time formats.
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Config.EndpointUrlSync
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Storage.URLSigner
  alias PhoenixKit.Offline
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Events, as: SettingsEvents
  alias PhoenixKit.Users.OAuthConfig
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.CountryData
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.TimeZone
  alias PhoenixKitWeb.Actor
  alias PhoenixKitWeb.Live.Settings.UrlTabs

  require Logger

  def mount(_params, _session, socket) do
    # Subscribe to settings changes for live updates (like entities does)
    if connected?(socket) do
      SettingsEvents.subscribe_to_settings()
    end

    # Load current settings from database. S007: this page never renders the
    # OAuth login secrets or AWS keys (that's the Authorization page's job),
    # so it has no reason to hold their real values in socket state at all —
    # list_public_settings/0 (an explicit allow list, not a redaction of
    # list_all_settings/0) leaves them out entirely.
    current_settings = Settings.list_public_settings()
    defaults = Settings.get_defaults()

    # Merge defaults with current settings to ensure all keys exist, then
    # take only the public keys again — defaults still lists the restricted
    # ones (with their harmless placeholder values), and the merge must not
    # reintroduce them. An unusable zone becomes "0" before the select is
    # built: a value that matches no option submits the first row
    # (Pacific/Midway) on the next save. A legacy offset such as "0" is not a
    # row on its own, so `options/1` adds it.
    merged_settings =
      Map.merge(defaults, current_settings)
      |> Map.take(Settings.public_setting_keys())
      |> TimeZone.coerce_site_zone()
      |> put_notification_link()

    setting_options =
      Map.put(
        Settings.get_setting_options(),
        "time_zone",
        TimeZone.options(selected: merged_settings["time_zone"])
      )

    # Create form changeset
    changeset = Settings.change_settings(merged_settings)

    socket =
      socket
      |> assign(:page_title, gettext("General"))
      |> assign(:page_subtitle, gettext("Configure system preferences and options"))
      |> assign(:page_section, gettext("Settings"))
      |> assign(:page_section_path, Routes.path("/admin/settings"))
      |> assign(:settings, merged_settings)
      # Track saved values separately
      |> assign(:saved_settings, merged_settings)
      |> assign(:setting_options, setting_options)
      |> assign(:country_options, CountryData.countries_for_select())
      |> assign(:changeset, changeset)
      |> assign(:saving, false)
      |> assign(:show_media_selector, false)
      |> assign(:media_selector_target, nil)
      # Resolved when the selector opens — the host hook may create a folder.
      |> assign(:branding_scope_folder, nil)
      |> assign(:primary_language_name, primary_language_name())
      |> assign(:offline_role_options, [])
      |> assign(
        :project_title,
        merged_settings["project_title"] || PhoenixKit.Config.project_title()
      )

    {:ok, socket}
  end

  # `notification_default_link` is not in `Settings.get_defaults/0`: a cleared
  # field means "not clickable", and an empty value of a key with a default is
  # written back as that default. So it is read here, or the form would show
  # "/admin" over the saved link and the next save would overwrite it.
  @notification_link "notification_default_link"
  @default_notification_link "/admin"

  defp put_notification_link(settings) do
    Map.put(
      settings,
      @notification_link,
      Settings.get_setting(@notification_link, @default_notification_link)
    )
  end

  defp primary_language_name do
    Languages.display_name(Languages.primary_language_code())
  end

  # The tab lives in the URL (`?tab=sessions`); see `UrlTabs`.
  def handle_params(params, _url, socket) do
    {:noreply,
     socket
     |> assign(:active_tab, UrlTabs.active(params, tabs()))
     |> assign_offline_role_options()}
  end

  # The roles offline mode can be limited to (Features tab). Read once, here
  # rather than in mount; a tab switch patches and keeps them.
  defp assign_offline_role_options(%{assigns: %{offline_role_options: [_ | _]}} = socket),
    do: socket

  defp assign_offline_role_options(socket) do
    # A role named like one of the stored markers could not be told apart.
    roles =
      Roles.list_roles()
      |> Enum.reject(&(&1.name in [Offline.all_roles(), Offline.no_roles()]))
      |> Enum.map(&%{name: &1.name, label: Roles.display_name(&1)})

    assign(socket, :offline_role_options, roles)
  end

  @doc false
  # The stored audience, for the template: `:all` or the role names.
  def offline_roles(settings), do: Offline.parse_roles(settings["offline_mode_roles"])

  # The audience arrives as a radio (`offline_mode_audience`) and a list of
  # role names (with a hidden "" so unticking every box still submits it);
  # the setting stores ":all", ":none" or the names one per line
  # (`Offline.encode_roles/1`).
  defp normalize_offline_params(params) do
    {audience, params} = Map.pop(params, "offline_mode_audience")
    {names, params} = Map.pop(params, "offline_mode_role_names", [])

    case audience do
      nil -> params
      "all" -> Map.put(params, "offline_mode_roles", Offline.all_roles())
      _only -> Map.put(params, "offline_mode_roles", Offline.encode_roles(List.wrap(names)))
    end
  end

  # The keys "Reset" puts back: those the fields of this page's tabs edit.
  # The Users page's keys the form carries as hidden fields
  # (`allow_registration`, `new_user_default_role`, `new_user_default_status`,
  # `track_registration_geolocation`) are not this page's, nor is the
  # Automatic cleanup tab's own form.
  @reset_keys ~w(
    project_title
    auth_logo_file_uuid
    site_icon_file_uuid
    default_tab_title
    show_admin_panel_label
    show_page_descriptions
    site_url
    main_page_path
    notifications_enabled
    notification_default_link
    mentions_enabled
    mentions_redact_titles
    offline_mode_enabled
    offline_mode_roles
    editor_default_mode
    time_zone
    date_format
    time_format
    format_country
    week_start_day
  )

  @doc false
  def reset_keys, do: @reset_keys

  # The Users page's keys the form carries as hidden fields.
  @carried_keys ~w(allow_registration new_user_default_role new_user_default_status
                   track_registration_geolocation)

  # The settings form requires these, so a reset writes them back. Read from the
  # database now: the copy from mount may be older than a change made on the
  # Users page since.
  defp stored_carried_settings do
    Settings.get_defaults()
    |> Map.merge(Settings.list_public_settings())
    |> Map.take(@carried_keys)
  end

  defp tabs do
    [
      %{id: "identity", label: gettext("Site Identity"), icon: "hero-identification"},
      %{id: "address", label: gettext("Site Address"), icon: "hero-globe-alt"},
      %{id: "features", label: gettext("Features"), icon: "hero-adjustments-horizontal"},
      %{id: "editor", label: gettext("Content Editor"), icon: "hero-pencil-square"},
      %{id: "datetime", label: gettext("Date & Time"), icon: "hero-clock"},
      # Its own form (`Cleanup`), so the page's Save and Reset are hidden there.
      %{id: "cleanup", label: gettext("Automatic cleanup"), icon: "hero-archive-box-x-mark"}
    ]
  end

  def handle_event("validate_settings", %{"settings" => settings_params}, socket) do
    settings_params = normalize_offline_params(settings_params)
    # Update the changeset with new values for validation
    changeset = Settings.validate_settings(settings_params)

    # Update the current settings to reflect the pending changes (but don't save to DB)
    socket =
      socket
      |> assign(:settings, settings_params)
      |> assign(:changeset, changeset)

    {:noreply, socket}
  end

  def handle_event("save_settings", %{"settings" => settings_params}, socket) do
    settings_params = normalize_offline_params(settings_params)
    socket = assign(socket, :saving, true)

    case Settings.update_settings(settings_params, history_opts(socket)) do
      {:ok, updated_settings} ->
        handle_settings_saved(socket, settings_params, updated_settings)

      {:error, errors} ->
        handle_settings_error(socket, errors)
    end
  end

  def handle_event("reset_to_defaults", _params, socket) do
    # S007: this page never manages the OAuth login secrets or AWS keys, so
    # reset must not touch them either — Settings.get_defaults/0 includes
    # them (aws_access_key_id/aws_secret_access_key can even default to the
    # host's real configured credentials via PhoenixKit.Config.AWS), and
    # update_settings/1 writes every key it's handed. Without this filter,
    # clicking "Reset" here would silently overwrite live OAuth/AWS
    # credentials the confirm dialog never mentions.
    #
    # Only the keys this page's own fields edit: the public keys include the
    # Authorization and Users pages' (sign-in methods, the failed sign-in
    # clean-up switch, registration), which the form carries at most as
    # hidden fields and the confirm dialog does not speak of.
    defaults =
      Settings.get_defaults()
      |> Map.put(@notification_link, @default_notification_link)
      |> Map.take(@reset_keys)
      |> Map.merge(stored_carried_settings())

    # Update public settings to defaults in database
    case Settings.update_settings(defaults, history_opts(socket)) do
      {:ok, updated_settings} ->
        # Sync site_url to Endpoint after reset
        EndpointUrlSync.sync()

        # Update socket with default settings. Keys the save left alone
        # (`settings.security` ones, for a holder without it) keep their values.
        updated_settings = Map.merge(socket.assigns.saved_settings, updated_settings)
        changeset = Settings.change_settings(updated_settings)

        socket =
          socket
          |> assign(:settings, updated_settings)
          |> assign(:saved_settings, updated_settings)
          |> assign(:changeset, changeset)
          |> assign(
            :setting_options,
            Map.put(
              socket.assigns.setting_options,
              "time_zone",
              TimeZone.options(selected: updated_settings["time_zone"])
            )
          )
          |> assign(
            :project_title,
            updated_settings["project_title"] ||
              PhoenixKit.Config.project_title()
          )
          |> put_flash(:info, gettext("Settings reset to defaults successfully"))

        {:noreply, socket}

      {:error, errors} ->
        error_msg = format_error_message(errors)

        socket =
          socket
          |> put_flash(:error, error_msg)

        {:noreply, socket}
    end
  end

  def handle_event("open_media_selector", %{"target" => target}, socket) do
    {:noreply,
     socket
     |> assign(
       :branding_scope_folder,
       PhoenixKit.UploadsParentFolder.resolve(:branding, Actor.uuid(socket), nil)
     )
     |> assign(:show_media_selector, true)
     |> assign(:media_selector_target, target)}
  end

  def handle_event("clear_image", %{"target" => target}, socket) do
    key = media_target_to_key(target)
    settings = Map.put(socket.assigns.settings, key, "")
    {:noreply, assign(socket, :settings, settings)}
  end

  # Who is saving, for the settings history (`PhoenixKit.Settings.History`).
  # `scope:` makes the save one on this person's behalf: without
  # `settings.security` the registration / default-role keys the form carries
  # as hidden fields are left alone, whatever the client sends.
  defp history_opts(socket) do
    [
      actor_uuid: Actor.uuid(socket),
      source: "settings",
      scope: socket.assigns[:phoenix_kit_current_scope]
    ]
  end

  ## Media selector callbacks

  def handle_info({:media_selected, file_uuids}, socket) do
    file_uuid = List.first(file_uuids) || ""
    key = media_target_to_key(socket.assigns.media_selector_target)
    settings = Map.put(socket.assigns.settings, key, file_uuid)

    {:noreply,
     socket
     |> assign(:settings, settings)
     |> assign(:show_media_selector, false)
     |> assign(:media_selector_target, nil)}
  end

  def handle_info({:media_selector_closed}, socket) do
    {:noreply,
     socket
     |> assign(:show_media_selector, false)
     |> assign(:media_selector_target, nil)}
  end

  # Every committed settings write is broadcast, including this page's own
  # saves; the page reloads from its own save handler, so the events are
  # accepted and ignored here rather than left to crash the process.
  def handle_info({:setting_changed, _key, _value}, socket) do
    {:noreply, socket}
  end

  def handle_info({:setting_deleted, _key}, socket) do
    {:noreply, socket}
  end

  defp media_target_to_key("logo"), do: "auth_logo_file_uuid"
  defp media_target_to_key("site_icon"), do: "site_icon_file_uuid"
  defp media_target_to_key(_), do: "auth_logo_file_uuid"

  # Handle successful settings save
  defp handle_settings_saved(socket, _settings_params_to_save, updated_settings) do
    # Sync site_url to Endpoint and reload OAuth configuration
    EndpointUrlSync.sync()
    OAuthConfig.configure_providers()

    # Update socket with new settings. Keys the save left alone
    # (`settings.security` ones, for a holder without it) keep their values.
    updated_settings = Map.merge(socket.assigns.saved_settings, updated_settings)
    changeset = Settings.change_settings(updated_settings)

    socket =
      socket
      |> assign(:settings, updated_settings)
      |> assign(:saved_settings, updated_settings)
      |> assign(:changeset, changeset)
      |> assign(:saving, false)
      |> assign(
        :project_title,
        updated_settings["project_title"] || PhoenixKit.Config.project_title()
      )
      |> put_flash(:info, gettext("Settings updated successfully"))

    {:noreply, socket}
  end

  # Handle settings save error
  defp handle_settings_error(socket, errors) do
    Logger.error("Settings save error: #{inspect(errors)}")

    error_msg = format_error_message(errors)

    socket =
      socket
      |> assign(:saving, false)
      |> put_flash(:error, error_msg)

    {:noreply, socket}
  end

  # Format error messages for display
  defp format_error_message(%Ecto.Changeset{} = changeset) do
    # Extract error messages from changeset
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc ->
        String.replace(acc, "%{#{key}}", to_string(value))
      end)
    end)
    |> Map.values()
    |> List.flatten()
    |> Enum.join(", ")
  end

  # Helper functions for template to show dropdown labels
  def get_timezone_label(value, setting_options) do
    Settings.get_timezone_label(value, setting_options)
  end

  def get_option_label(value, options) do
    Settings.get_option_label(value, options)
  end

  # Helper functions for template to show current format examples
  def get_current_date_example(format) do
    UtilsDate.format_date(Date.utc_today(), format)
  end

  def get_current_time_example(format) do
    UtilsDate.format_time(Time.utc_now(), format)
  end

  def signed_preview_url(file_uuid, variant) do
    URLSigner.signed_url(file_uuid, variant)
  end

  # Host shown in the browser-tab preview's address bar. Best-effort — the
  # mockup is decorative, so any failure just falls back to a placeholder.
  def site_host do
    case URI.parse(Routes.url("/")).host do
      host when is_binary(host) and host != "" -> host
      _ -> "example.com"
    end
  rescue
    _ -> "example.com"
  end
end
