defmodule PhoenixKitWeb.Live.Settings.IntegrationForm do
  @moduledoc """
  Form page for adding or editing an integration connection.

  - `:new` action — shows provider picker, then setup form with instructions
  - `:edit` action — shows the setup form for an existing connection
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.IntegrationsUI,
    only: [
      provider_picker: 1,
      setup_field: 1,
      validation_note_style: 1,
      connection_usage: 1,
      integration_error: 1,
      setup_instructions: 1
    ]

  import PhoenixKitWeb.Components.Core.SESRegionCheck,
    only: [
      check_button: 1,
      credential_attrs: 5,
      name_attrs: 4,
      region_check: 1,
      region_field: 4,
      typed_value: 4
    ]

  require Logger

  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Events
  alias PhoenixKit.Integrations.OAuth
  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Integrations.Telegram.SiteBot
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Actor
  alias PhoenixKitWeb.Components.Core.IntegrationsUI
  alias PhoenixKitWeb.Live.Integrations.SESProvisionState
  alias PhoenixKitWeb.Live.Integrations.SESRegionCheckState
  alias PhoenixKitWeb.Live.Integrations.SESSetupScriptState
  alias PhoenixKitWeb.PageHeading

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe()

    project_title = Settings.get_project_title()

    socket =
      socket
      |> assign(:page_title, gettext("Add Integration"))
      |> assign(:project_title, project_title)
      |> assign(:current_path, Routes.path("/admin/settings/integrations"))
      |> assign(:providers, Providers.for_scope(:system))
      |> assign(:selected_provider, nil)
      |> assign(:provider, nil)
      |> assign(:name, nil)
      |> assign(:uuid, nil)
      |> assign(:storage_usage, [])
      |> assign(:data, %{})
      |> assign(:success, nil)
      |> assign(:error, nil)
      |> assign(:warning, nil)
      |> assign(:new_name, "")
      |> assign(:form_values, %{})
      |> assign(:testing, false)
      |> assign(:saving, false)
      |> assign(:oauth_state, nil)
      |> assign(:site_bot, false)
      |> assign(:site_bot_webhook, false)
      |> SESRegionCheckState.init(%{})
      |> SESSetupScriptState.init()
      |> SESProvisionState.attach()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, url, socket) do
    # Store the base redirect URI from the actual browser URL so that
    # OAuth callbacks use the same origin Google will redirect to.
    redirect_uri =
      case URI.parse(url) do
        %{scheme: scheme, authority: authority, path: path}
        when is_binary(scheme) and is_binary(authority) ->
          "#{scheme}://#{authority}#{path}"

        _ ->
          nil
      end

    socket = assign(socket, redirect_uri: redirect_uri, url_path: URI.parse(url).path)
    socket = apply_action(socket, socket.assigns.live_action, params)
    {:noreply, socket}
  end

  defp region_changed(socket, params) do
    socket
    |> SESRegionCheckState.region_changed(params)
    |> SESSetupScriptState.remember_connection_name(params)
  end

  defp apply_action(socket, :new, params) do
    # `?provider=key` opens the form on that provider (another page links here,
    # e.g. the storage bucket form's "Add a connection"). Only a provider a
    # website-wide connection may use is taken; anything else shows the picker.
    picker =
      IntegrationsUI.picker_state(
        Providers.for_scope(:system),
        params,
        :system,
        socket.assigns.url_path
      )

    key =
      if is_binary(params["provider"]), do: hd(String.split(params["provider"], ":", parts: 2))

    provider = Enum.find(picker.providers, &(&1.key == key))

    socket
    |> assign(:picker, picker)
    |> assign(:providers, picker.providers)
    |> assign(:page_title, gettext("Add Integration"))
    |> assign(:page_heading, nil)
    |> assign(:selected_provider, provider && provider.key)
    |> assign(:provider, provider)
    |> assign(:name, nil)
    |> assign(:new_name, "")
    |> assign(:uuid, nil)
    |> assign(:success, nil)
    |> assign(:warning, nil)
    |> assign(:error, nil)
    |> assign(:data, %{})
    |> assign(:form_values, Map.take(params, ["source_bucket_uuid"]))
    |> SESRegionCheckState.init(%{})
    |> SESSetupScriptState.init()
  end

  defp apply_action(socket, :edit, %{"uuid" => uuid} = params) do
    # Owner-scoped edit-load: the system form only ever loads SYSTEM
    # connections, so a crafted URL to a user's personal uuid fails closed
    # (redirects) instead of rendering that user's decrypted credentials.
    case Integrations.get_integration_by_uuid(uuid, :system) do
      {:ok, %{provider: provider_key, name: name, data: data}} ->
        provider = Providers.get(provider_key)

        socket =
          socket
          |> assign(:selected_provider, provider_key)
          |> assign(:provider, provider)
          |> assign(:name, name)
          |> assign_edit_titles()
          |> assign(:uuid, uuid)
          |> assign(:storage_usage, Integrations.usage(uuid, owner: :system))
          |> assign(
            :bucket_uses,
            Map.get(Storage.bucket_counts_by_connection(), uuid, 0)
          )
          |> assign(:data, data)
          |> assign(:site_bot, provider_key == "telegram" and SiteBot.selected?(uuid))
          |> assign(:site_bot_webhook, false)
          # Values typed on /new (a dry-run Test) are saved by now. Kept, they
          # would be rendered as typed — a secret included — on the edit page
          # that Create patches to.
          |> assign(:form_values, IntegrationsUI.source_prefill(data, params))
          |> SESRegionCheckState.init(data)
          |> SESSetupScriptState.init()

        # Handle OAuth callback (code in query params).
        # Only process during live WebSocket connection — during dead
        # (static) render the internal URI may differ from the external
        # URL (e.g. http vs https behind a reverse proxy), causing
        # redirect_uri mismatch with Google's token endpoint.
        if connected?(socket) do
          case params do
            %{"code" => code, "state" => state} when is_binary(code) and code != "" ->
              handle_oauth_callback(uuid, code, state, socket)

            %{"code" => code} when is_binary(code) and code != "" ->
              handle_oauth_callback(uuid, code, nil, socket)

            %{"error" => error} ->
              description = params["error_description"] || error
              clean_path = Routes.path("/admin/settings/integrations/#{uuid}")

              socket
              |> put_flash(
                :error,
                gettext("Authorization failed: %{reason}", reason: description)
              )
              |> push_navigate(to: clean_path)

            _ ->
              socket
          end
        else
          socket
        end

      {:error, _} ->
        socket
        |> put_flash(:error, gettext("Integration not found"))
        |> push_navigate(to: Routes.path("/admin/settings/integrations"))
    end
  end

  defp apply_action(socket, :edit, _params) do
    socket
    |> put_flash(:error, gettext("Invalid integration URL"))
    |> push_navigate(to: Routes.path("/admin/settings/integrations"))
  end

  # The connection as the list names it: the service, and the connection's own
  # name beside it unless it is the unnamed "default" one. Called again after a
  # rename or a save, which can change the name.
  defp assign_edit_titles(socket) do
    PageHeading.assign_edit(socket, connection_label(socket.assigns))
  end

  defp connection_label(%{provider: provider, name: name, selected_provider: provider_key}) do
    service = (provider && provider.name) || provider_key

    if name in [nil, "", "default"], do: service, else: "#{service} · #{name}"
  end

  # Dependencies disable removal in the UI and are enforced by the context.
  defp delete_confirm(0, false),
    do: gettext("Permanently delete this connection? This cannot be undone.")

  defp delete_confirm(count, false) do
    ngettext(
      "%{count} storage bucket uses this connection and prevents its removal.",
      "%{count} storage buckets use this connection and prevent its removal.",
      count
    )
  end

  # The website's notification bot: every user who linked a chat to it stops
  # getting Telegram notifications, and has to link again to a new one.
  defp delete_confirm(count, true) do
    gettext(
      "This is the website's Telegram bot for user notifications — everyone who linked a chat to it will stop receiving them. %{rest}",
      rest: delete_confirm(count, false)
    )
  end

  # ---------------------------------------------------------------------------
  # Events — provider selection (new mode)
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event(event, _params, %{assigns: %{live_action: :edit}} = socket)
      when event in ["select_provider", "back_to_providers", "filter_service"],
      do: {:noreply, socket}

  # The temporary admin key form is running: the connection form is disabled in
  # the page, and a hand-made event does nothing either (a second Create would
  # make a duplicate connection). The SES panel's own events are refused too:
  # the run fixed its region and user name at start, and a change mid-run would
  # desync what the page shows from what the run saves.
  def handle_event(event, _params, %{assigns: %{provision: %{running?: true}}} = socket)
      when event in [
             "save_form",
             "create_connection",
             "save_setup",
             "rename_connection",
             "delete_connection",
             "aws_region_changed",
             "ses_user_name_changed",
             "ses_connection_name_blurred",
             "disconnect_account"
           ],
      do: {:noreply, socket}

  def handle_event("filter_service", %{"service" => service}, socket) do
    picker = socket.assigns.picker

    if !picker.context["source_bucket_uuid"] and (service == "" or service in picker.services) do
      {:noreply,
       push_patch(socket,
         to:
           IntegrationsUI.picker_path(socket.assigns.url_path, picker.context, %{
             "service" => service
           })
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_provider", %{"provider" => provider_key}, socket) do
    case Enum.find(socket.assigns.providers, &(&1.key == provider_key)) do
      nil ->
        {:noreply, socket}

      provider ->
        {:noreply,
         push_patch(socket,
           to:
             IntegrationsUI.picker_path(socket.assigns.url_path, socket.assigns.picker.context, %{
               "provider" => provider.key
             })
         )}
    end
  end

  def handle_event("back_to_providers", _params, socket) do
    {:noreply,
     socket
     |> SESSetupScriptState.reset()
     |> SESProvisionState.reset()
     |> push_patch(
       to: IntegrationsUI.picker_path(socket.assigns.url_path, socket.assigns.picker.context, %{})
     )}
  end

  # ---------------------------------------------------------------------------
  # Events — create new connection
  # ---------------------------------------------------------------------------

  def handle_event("create_connection", %{"name" => name} = params, socket) do
    case SESRegionCheckState.region_error(socket, params) do
      nil -> create_connection(name, params, socket)
      message -> {:noreply, assign(socket, :error, message)}
    end
  end

  # ---------------------------------------------------------------------------
  # Events — save setup credentials (edit mode)
  # ---------------------------------------------------------------------------

  def handle_event("save_setup", params, socket) do
    save_setup_fields(socket.assigns.uuid, socket.assigns.selected_provider, params, socket)
  end

  # ---------------------------------------------------------------------------
  # Events — OAuth disconnect
  # ---------------------------------------------------------------------------

  # The button renders only for an OAuth connection that is connected; the
  # server checks the same, so a hand-made event on another provider's page
  # cannot wipe a non-OAuth connection's fields (disconnect keeps only
  # provider/auth_type/name/owner for them).
  def handle_event(
        "disconnect_account",
        _params,
        %{assigns: %{provider: %{auth_type: :oauth2}}} = socket
      ) do
    uuid = socket.assigns.uuid

    case Integrations.disconnect(uuid, Actor.uuid(socket)) do
      :ok ->
        data =
          case Integrations.get_integration_by_uuid(uuid, :system) do
            {:ok, %{data: data}} -> data
            _ -> %{}
          end

        {:noreply,
         socket
         |> assign(:data, data)
         |> assign(:success, gettext("Account disconnected"))
         |> assign(:error, nil)}

      {:error, reason} ->
        {:noreply, assign(socket, :error, integration_error(reason))}
    end
  end

  def handle_event("disconnect_account", _params, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Events — OAuth connect
  # ---------------------------------------------------------------------------

  def handle_event("connect_oauth", _params, socket) do
    uuid = socket.assigns.uuid

    redirect_uri =
      socket.assigns[:redirect_uri] ||
        build_redirect_uri(socket, uuid)

    state = OAuth.generate_state()

    case Integrations.authorization_url(uuid, redirect_uri, nil, state) do
      {:ok, url} ->
        # Store state in integration data for verification on callback
        save_oauth_state(uuid, state)
        {:noreply, redirect(socket, external: url)}

      {:error, :client_id_not_configured} ->
        {:noreply, assign(socket, :error, gettext("Please save your Client ID first"))}

      {:error, _} ->
        {:noreply, assign(socket, :error, gettext("Failed to build authorization URL"))}
    end
  end

  # A field that re-shapes the form (the object-storage service) changed: keep
  # what is typed so far and render the fields the new choice asks for. Only
  # the declared keys are taken, and the name is kept so the re-render does not
  # blank it.
  def handle_event("setup_changed", params, socket) do
    provider = socket.assigns.provider
    keys = Enum.map(provider.setup_fields, & &1.key)

    # Seed only the service from saved data: secrets must never become typed
    # values and be echoed into the page. This also preserves an inferred
    # legacy service on the first change to another field.
    previous =
      Map.put_new(
        socket.assigns.form_values,
        "service",
        Providers.setup_saved(provider, socket.assigns.data, %{})["service"]
      )

    typed = Providers.setup_changed(provider, previous, Map.take(params, keys))

    socket = assign(socket, :form_values, typed)

    socket =
      if socket.assigns.name == nil and is_binary(params["name"]),
        do:
          socket
          |> assign(:new_name, params["name"])
          |> SESSetupScriptState.remember_connection_name(params),
        else: socket

    {:noreply, socket}
  end

  # The Amazon SES region select (its own `phx-change`). The event may carry the
  # whole form, the secret included: only `aws_region` is read.
  def handle_event("aws_region_changed", params, socket) do
    if socket.assigns.selected_provider == "aws_ses",
      do: {:noreply, region_changed(socket, params)},
      else: {:noreply, socket}
  end

  # The connection name input lost focus (`phx-blur` of a new Amazon SES form): its
  # own value only, for the proposed IAM user name.
  def handle_event("ses_connection_name_blurred", params, socket) do
    if socket.assigns.selected_provider == "aws_ses",
      do: {:noreply, SESSetupScriptState.connection_name_blurred(socket, params)},
      else: {:noreply, socket}
  end

  # The IAM user name input of the CloudShell script (its own `phx-change`).
  def handle_event("ses_user_name_changed", params, socket) do
    if socket.assigns.selected_provider == "aws_ses",
      do: {:noreply, SESSetupScriptState.user_name_changed(socket, params)},
      else: {:noreply, socket}
  end

  # The temporary admin key form of the Amazon SES instructions. The event name
  # is the client's: the provider and the scope are checked here, and the params
  # (the admin secret is in them) go straight to the state module, which turns
  # them into a struct on its first line. Nothing else happens in this clause.
  def handle_event("provision_ses", params, %{assigns: %{selected_provider: "aws_ses"}} = socket),
    do: {:noreply, SESProvisionState.start(socket, params)}

  def handle_event("provision_ses", _params, socket), do: {:noreply, socket}

  def handle_event("dismiss", _params, socket) do
    {:noreply, assign(socket, success: nil, error: nil, warning: nil)}
  end

  # ---------------------------------------------------------------------------
  # Events — Unified form save (top-of-page Save button)
  # ---------------------------------------------------------------------------
  #
  # Dispatches based on current state and the optional `_intent`
  # flag (set by the Test Connection or Check regions submit button):
  #
  # - `_intent: "probe_regions"` (Amazon SES, either mode) → read what
  #   the typed key may do in each region; never saves or renames.
  #   First, so no other clause sees the intent.
  # - `@name == nil` + `_intent: "test"` → /new flow, transient
  #   validation against the inputted credentials WITHOUT
  #   persisting. Lets the operator dry-run a key before committing
  #   to a connection row.
  # - `@name == nil` (no test intent) → create mode →
  #   `create_connection` (creates the storage row + saves
  #   credentials in one shot)
  # - `@name != nil` and posted name differs from current → rename
  #   first, then save credentials against the new name
  # - `@name != nil` and posted name matches → just save credentials
  #   (and `apply_save_outcome/2` may auto-test, see save_setup_fields)

  def handle_event("save_form", %{"_intent" => "probe_regions"} = params, socket) do
    if socket.assigns.selected_provider == "aws_ses",
      do: {:noreply, SESRegionCheckState.probe(socket, params)},
      else: {:noreply, socket}
  end

  def handle_event("save_form", params, socket) do
    cond do
      socket.assigns.name == nil and params["_intent"] == "test" ->
        test_credentials_dry_run(params, socket)

      socket.assigns.name == nil ->
        # New connection — delegate to the existing create flow.
        handle_event("create_connection", params, socket)

      params["name"] && String.trim(params["name"]) != socket.assigns.name ->
        save_form_with_rename(params, socket)

      true ->
        # No rename — just save credentials.
        handle_event("save_setup", params, socket)
    end
  end

  # ---------------------------------------------------------------------------
  # Events — Delete connection (Danger Zone)
  # ---------------------------------------------------------------------------

  # Telegram: deliver users' notifications through this website bot. The
  # checkbox is a phx-change form, so the hidden "false" fallback is what
  # arrives when it is cleared. A cleared box turns delivery off only for this
  # connection's bot: the site may have another one chosen.
  def handle_event("set_site_bot", %{"enabled" => enabled}, socket)
      when is_binary(socket.assigns.uuid) do
    uuid = socket.assigns.uuid
    opts = [actor_uuid: Actor.uuid(socket), source: "integrations"]

    result =
      if enabled == "true",
        do: SiteBot.select(uuid, opts),
        else: SiteBot.deselect(uuid, opts)

    socket =
      case result do
        :ok -> assign(socket, :site_bot, SiteBot.selected?(uuid))
        _ -> assign(socket, :error, gettext("Could not change this setting."))
      end

    {:noreply, check_site_bot_webhook(socket)}
  end

  # No saved connection yet (new mode): nothing to choose.
  def handle_event("set_site_bot", _params, socket), do: {:noreply, socket}

  def handle_event("delete_connection", _params, socket) do
    case Integrations.remove_connection(socket.assigns.uuid, Actor.uuid(socket)) do
      :ok ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Connection removed"))
         |> push_navigate(to: Routes.path("/admin/settings/integrations"))}

      {:error, reason} ->
        {:noreply, assign(socket, :error, integration_error(reason))}
    end
  end

  # ---------------------------------------------------------------------------
  # Events — Rename connection (edit mode, non-default only)
  # ---------------------------------------------------------------------------

  def handle_event("rename_connection", %{"name" => new_name}, socket) do
    case Integrations.rename_connection(socket.assigns.uuid, new_name, Actor.uuid(socket)) do
      {:ok, data} ->
        # URL is uuid-based, so a rename doesn't change the route — just
        # update local assigns and surface a success flash. The list page
        # picks up the new name through the `:integration_connection_renamed`
        # broadcast.
        socket =
          socket
          |> assign(:name, new_name)
          |> assign_edit_titles()
          |> assign(:data, data)
          |> assign(:success, gettext("Connection renamed"))
          |> assign(:error, nil)

        {:noreply, socket}

      {:error, :empty_name} ->
        {:noreply, assign(socket, :error, gettext("Connection name can't be blank."))}

      {:error, _other} ->
        {:noreply, assign(socket, :error, gettext("Failed to rename connection."))}
    end
  end

  # ---------------------------------------------------------------------------
  # Async handlers
  # ---------------------------------------------------------------------------

  @impl true
  def handle_info(:do_test_connection, socket) do
    uuid = socket.assigns.uuid
    actor = Actor.uuid(socket)
    result = Integrations.validate_connection(uuid, actor)
    Integrations.record_validation(uuid, result)

    data =
      case Integrations.get_integration_by_uuid(uuid, :system) do
        {:ok, %{data: d}} -> d
        _ -> socket.assigns.data
      end

    socket =
      case result do
        :ok ->
          socket
          |> assign(:data, data)
          |> assign(:success, gettext("Connection verified"))
          |> assign(:error, nil)
          |> assign(:warning, nil)

        # The check passed but could not verify everything — say so instead of
        # showing a bare "verified" the operator would read as "sending works".
        {:ok, note} ->
          socket
          |> assign(:data, data)
          |> assign(
            :success,
            "#{gettext("Connection verified")} — #{Integrations.note_text({:ok, note})}"
          )
          |> assign(:error, nil)
          |> assign(:warning, nil)

        # Neither a pass nor a failure — this provider has no way to check a
        # connection at all, so nothing ran. Saying "verified" would repeat
        # the bug this exists to fix; saying "failed" would blame the
        # operator for something that was never attempted.
        :unverified ->
          socket
          |> assign(:data, data)
          |> assign(:warning, gettext("Not tested — this provider has no connection check"))
          |> assign(:success, nil)
          |> assign(:error, nil)

        {:error, reason} ->
          socket
          |> assign(:data, data)
          |> assign(:error, "#{gettext("Test failed")}: #{reason}")
          |> assign(:success, nil)
          |> assign(:warning, nil)
      end

    {:noreply, socket |> assign(:testing, false) |> check_site_bot_webhook()}
  end

  # PubSub: reload data when integrations change
  def handle_info({event, _, _}, socket)
      when event in [
             :integration_setup_saved,
             :integration_connected,
             :integration_connection_added,
             :integration_validated
           ],
      do: {:noreply, reload_data(socket)}

  def handle_info({event, _}, socket)
      when event in [:integration_disconnected, :integration_connection_removed],
      do: {:noreply, reload_data(socket)}

  # Catch-all to prevent crashes from unexpected messages
  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:probe_regions, result, socket),
    do: {:noreply, SESRegionCheckState.finished(socket, result)}

  def handle_async(:provision_ses, result, socket),
    do: {:noreply, SESProvisionState.provisioned(socket, result)}

  def handle_async(:activate_ses, result, socket),
    do: {:noreply, SESProvisionState.activated(socket, result)}

  def handle_async(:save_storage, {:ok, {uuid, result}}, socket) do
    socket = assign(socket, :saving, false)

    if socket.assigns.uuid == uuid,
      do: save_setup_result(socket, result),
      else: {:noreply, socket}
  end

  def handle_async(:save_storage, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:saving, false)
     |> assign(:error, gettext("Saving stopped unexpectedly. Refresh before trying again."))}
  end

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp create_connection(name, params, socket) do
    provider_key = socket.assigns.selected_provider
    name = String.trim(name)

    case Integrations.add_configured_connection(
           provider_key,
           name,
           extract_setup_attrs(provider_key, params),
           Actor.uuid(socket),
           owner: :system
         ) do
      {:ok, %{uuid: uuid, data: data}} ->
        {:noreply,
         socket
         |> assign(name: name, uuid: uuid, data: data, error: nil)
         |> push_patch(to: Routes.path("/admin/settings/integrations/#{uuid}"))
         |> apply_save_outcome(data)}

      {:error, :empty_name} ->
        {:noreply,
         socket
         |> assign(:new_name, name)
         |> SESSetupScriptState.remember_connection_name(params)
         |> assign(:form_values, kept_after_failed_create(provider_key, params))
         |> assign(:error, gettext("Please enter a connection name."))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:new_name, name)
         |> SESSetupScriptState.remember_connection_name(params)
         |> assign(:form_values, kept_after_failed_create(provider_key, params))
         |> assign(:error, integration_error(reason))}
    end
  end

  defp handle_oauth_callback(uuid, code, state, socket) do
    clean_path = Routes.path("/admin/settings/integrations/#{uuid}")

    # Verify CSRF state token if one was stored
    case verify_oauth_state(uuid, state) do
      :ok ->
        # Use the actual browser URL as redirect_uri (must match what was sent to Google)
        redirect_uri =
          socket.assigns[:redirect_uri] ||
            build_redirect_uri(socket, uuid)

        case Integrations.exchange_code(uuid, code, redirect_uri, Actor.uuid(socket)) do
          {:ok, _data} ->
            push_navigate(socket, to: clean_path)

          {:error, reason} ->
            Logger.warning("[IntegrationForm] OAuth callback failed: #{inspect(reason)}")

            socket
            |> put_flash(:error, gettext("Failed to connect. Please try again."))
            |> push_navigate(to: clean_path)
        end

      {:error, :state_mismatch} ->
        Logger.warning("[IntegrationForm] OAuth state mismatch for #{uuid}")

        socket
        |> put_flash(:error, gettext("Security check failed. Please try connecting again."))
        |> push_navigate(to: clean_path)
    end
  end

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  # Probe the provider's API with the values currently in the form,
  # without writing anything to storage. Used by Test Connection on
  # /new — operator wants to verify the api_key works before
  # committing to a connection row that might end up half-baked if
  # the test fails.
  #
  # Captures the typed-but-unsaved values onto socket assigns so the
  # form re-renders with what the user just typed, not the (still
  # empty) saved `@data`. Without this, a failed test would clear
  # the api_key field — confusing UX, makes it look like the form
  # ate the input.
  defp test_credentials_dry_run(params, socket) do
    provider_key = socket.assigns.selected_provider
    attrs = extract_setup_attrs(provider_key, params)
    name = String.trim(params["name"] || "")

    # The values are kept for the re-render, the Amazon SES secret excepted: its
    # input keeps the browser's own text (see `kept_after_failed_create/2`).
    socket =
      socket
      |> assign(:new_name, name)
      |> SESSetupScriptState.remember_connection_name(params)
      |> assign(:form_values, kept_after_failed_create(provider_key, params))

    case Integrations.validate_credentials(provider_key, attrs) do
      :ok ->
        {:noreply,
         socket
         |> assign(:success, gettext("Connection verified"))
         |> assign(:error, nil)
         |> assign(:warning, nil)}

      {:ok, note} ->
        {:noreply,
         socket
         |> assign(
           :success,
           "#{gettext("Connection verified")} — #{Integrations.note_text({:ok, note})}"
         )
         |> assign(:error, nil)
         |> assign(:warning, nil)}

      # See the matching :unverified clause in handle_info(:do_test_connection, _) —
      # same "neither pass nor fail" case, hit here before the row even exists.
      :unverified ->
        {:noreply,
         socket
         |> assign(:warning, gettext("Not tested — this provider has no connection check"))
         |> assign(:success, nil)
         |> assign(:error, nil)}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:error, "#{gettext("Test failed")}: #{reason}")
         |> assign(:success, nil)
         |> assign(:warning, nil)}
    end
  end

  defp save_form_with_rename(params, socket) do
    save_setup_fields(socket.assigns.uuid, socket.assigns.selected_provider, params, socket)
  end

  defp save_setup_fields(uuid, provider_key, params, socket) do
    case SESRegionCheckState.region_error(socket, params) do
      nil -> do_save_setup_fields(uuid, provider_key, params, socket)
      message -> {:noreply, assign(socket, :error, message)}
    end
  end

  defp do_save_setup_fields(uuid, provider_key, params, socket) do
    attrs = Providers.setup_edit_attrs(Providers.get(provider_key), socket.assigns.data, params)
    actor = Actor.uuid(socket)
    name = String.trim(params["name"] || socket.assigns.name)

    if provider_key == "object_storage" and socket.assigns.storage_usage != [] do
      {:noreply,
       socket
       |> assign(:saving, true)
       |> start_async(:save_storage, fn ->
         {uuid, Integrations.update_connection(uuid, name, attrs, actor)}
       end)}
    else
      save_setup_result(socket, Integrations.update_connection(uuid, name, attrs, actor))
    end
  end

  defp save_setup_result(socket, {:ok, data}) do
    socket =
      socket
      |> assign(:name, data["name"])
      |> assign_edit_titles()
      |> SESRegionCheckState.credentials_saved()

    {:noreply,
     socket
     |> assign(:data, data)
     |> assign(:error, nil)
     |> assign(:form_values, %{})
     |> apply_save_outcome(data)}
  end

  defp save_setup_result(socket, {:error, reason}) do
    {:noreply,
     socket
     |> assign(:storage_usage, Integrations.usage(socket.assigns.uuid))
     |> assign(:error, integration_error(reason))}
  end

  # Choose the right post-save UI state. Two cases:
  #
  #   1. The save left the integration in a state we can immediately
  #      validate (`status in [configured, connected, error]`).
  #      Trigger the auto-test and let the test result own the
  #      success message — don't pre-set `success: "Saved"` first,
  #      otherwise the user sees a flash of "Saved" before
  #      "Connection verified" replaces it. The `"error"` case
  #      matters: a connection currently in error state still has
  #      credentials, the operator just edited them to (presumably)
  #      fix the problem, so we should re-test to either confirm
  #      the recovery or report the new error. This list mirrors
  #      the Test Connection button's visibility guard in the
  #      template — they have to stay in sync.
  #
  #   2. No test will fire — typically OAuth setup with no access
  #      token yet (`status: disconnected`). The user still needs to
  #      run the OAuth dance via "Connect Account". Surface "Saved"
  #      so they know their setup credentials persisted, then they
  #      can move on to the connect step.
  defp apply_save_outcome(socket, %{"status" => status} = _data)
       when status in ["configured", "connected", "error"] do
    send(self(), :do_test_connection)

    socket
    |> assign(:testing, true)
    |> assign(:success, nil)
  end

  defp apply_save_outcome(socket, _data) do
    assign(socket, :success, gettext("Saved"))
  end

  defp extract_setup_attrs(provider_key, params) do
    Providers.setup_attrs(Providers.get(provider_key), params)
  end

  # What a failed Create, or a Test on /new, keeps for the re-render. The Amazon SES inputs sit in
  # `phx-update="ignore"` wrappers and keep the browser's own text, so a typed
  # secret has no reason to sit in the LiveView state; every other provider
  # still gets its typed values back.
  defp kept_after_failed_create("aws_ses" = provider_key, params) do
    secret_keys =
      for %{type: :password, key: key} <- Providers.get(provider_key).setup_fields, do: key

    provider_key |> extract_setup_attrs(params) |> Map.drop(secret_keys)
  end

  defp kept_after_failed_create(provider_key, params),
    do: extract_setup_attrs(provider_key, params)

  # Linking reads the bot's updates, which Telegram refuses on a bot with a
  # webhook — say so while the admin is looking, not when a user's link
  # silently never completes.
  defp check_site_bot_webhook(%{assigns: %{site_bot: true, uuid: uuid}} = socket) do
    assign(socket, :site_bot_webhook, SiteBot.webhook_set?(uuid))
  end

  defp check_site_bot_webhook(socket), do: assign(socket, :site_bot_webhook, false)

  defp reload_data(socket) do
    if socket.assigns[:uuid] do
      data =
        case Integrations.get_integration_by_uuid(socket.assigns.uuid, :system) do
          {:ok, %{data: d}} -> d
          _ -> %{}
        end

      assign(socket, :data, data)
    else
      socket
    end
  end

  defp save_oauth_state(uuid, state) do
    case Integrations.get_integration_by_uuid(uuid, :system) do
      {:ok, %{data: data}} ->
        Integrations.save_setup(uuid, Map.put(data, "oauth_state", state))

      _ ->
        :ok
    end
  end

  defp verify_oauth_state(uuid, callback_state) do
    case Integrations.get_integration_by_uuid(uuid, :system) do
      {:ok, %{data: %{"oauth_state" => stored_state} = data}}
      when is_binary(stored_state) and stored_state != "" ->
        if is_binary(callback_state) and Plug.Crypto.secure_compare(callback_state, stored_state) do
          # Clear the used state token. Written as blank, not dropped:
          # `save_setup/2` merges onto the stored row, so a missing key would
          # leave the token in place and replayable. A blank one is refused
          # by the guard above.
          Integrations.save_setup(uuid, Map.put(data, "oauth_state", ""))
          :ok
        else
          {:error, :state_mismatch}
        end

      _ ->
        # No state stored: either someone bypassed `connect_oauth` (which
        # always calls `save_oauth_state/2` before the redirect, see
        # `:227`) or the row was modified between authorize and callback.
        # Both shapes are CSRF-relevant — refuse rather than silently
        # accepting. Pre-2026-05 the lenient `:ok` here was justified by
        # an older flow that didn't save state; that flow is gone.
        {:error, :state_mismatch}
    end
  end

  defp build_redirect_uri(socket, uuid) do
    base = Settings.get_setting("site_url", "")
    locale = socket.assigns[:current_locale_base]
    path = Routes.path("/admin/settings/integrations/#{uuid}", locale: locale)

    if is_binary(base) and base != "" do
      "#{String.trim_trailing(base, "/")}#{path}"
    else
      Logger.warning(
        "[IntegrationForm] site_url not configured — using localhost fallback for OAuth redirect URI"
      )

      "http://localhost:4000#{path}"
    end
  end

  defp has_setup_credentials?(data, provider) do
    Enum.all?(provider.setup_fields, fn field ->
      if field.required do
        val = data[field.key]
        is_binary(val) and val != ""
      else
        true
      end
    end)
  end

  defp format_date(nil), do: ""

  defp format_date(iso_string) when is_binary(iso_string) do
    case DateTime.from_iso8601(iso_string) do
      {:ok, dt, _} -> Calendar.strftime(dt, "%Y-%m-%d")
      _ -> iso_string
    end
  end

  # Humanize a UTC ISO8601 timestamp into a relative phrase like
  # "2 hours ago" / "3 days ago" / "Apr 28 2026". Falls back to the
  # raw string on parse failure.
  defp format_relative(nil), do: nil
  defp format_relative(""), do: nil

  defp format_relative(iso_string) when is_binary(iso_string) do
    case DateTime.from_iso8601(iso_string) do
      {:ok, dt, _} ->
        diff_seconds = DateTime.diff(DateTime.utc_now(), dt, :second)

        cond do
          diff_seconds < 0 -> UtilsDate.short_with_year(dt)
          diff_seconds < 60 -> gettext("just now")
          diff_seconds < 3600 -> gettext_minutes(div(diff_seconds, 60))
          diff_seconds < 86_400 -> gettext_hours(div(diff_seconds, 3600))
          diff_seconds < 7 * 86_400 -> gettext_days(div(diff_seconds, 86_400))
          true -> UtilsDate.short_with_year(dt)
        end

      _ ->
        iso_string
    end
  end

  defp gettext_minutes(1), do: gettext("1 minute ago")
  defp gettext_minutes(n), do: gettext("%{n} minutes ago", n: n)

  defp gettext_hours(1), do: gettext("1 hour ago")
  defp gettext_hours(n), do: gettext("%{n} hours ago", n: n)

  defp gettext_days(1), do: gettext("1 day ago")
  defp gettext_days(n), do: gettext("%{n} days ago", n: n)
end
