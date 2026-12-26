defmodule PhoenixKitWeb.Live.Settings.Console do
  @moduledoc """
  Settings → Console: links this site to a PhoenixKit Console (phoenixkit.eu by default,
  or any site running the console module) and shows how its check-ins are going.

  Gated by `settings.security` (`SecurityGate`, on mount and every event): linking decides
  what leaves the site. See `PhoenixKit.ConsoleAgent` for the flow.

  `/admin/settings/console/callback` is where the console sends the admin back after
  approving; it finishes the exchange (connected render only, the code is single use) and
  patches back to the page.
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.ConsoleAgent
  alias PhoenixKit.ConsoleAgent.{CheckInWorker, Items, Live, Notices}
  alias PhoenixKit.Integrations.Encryption
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: DateUtils
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Actor
  alias PhoenixKitWeb.Live.Settings.SecurityGate

  @refresh_ms 10_000

  def mount(params, session, socket) do
    if SecurityGate.allowed?(socket),
      do: do_mount(params, session, SecurityGate.attach(socket)),
      else: {:ok, SecurityGate.refuse(socket)}
  end

  defp do_mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    socket =
      socket
      |> assign(:page_title, gettext("Console"))
      |> assign(
        :page_subtitle,
        gettext("Link this site to a PhoenixKit Console to see it with your other sites.")
      )
      |> assign(:encrypted?, Encryption.enabled?())
      |> assign(:page_section, gettext("Settings"))
      |> assign(:page_section_path, Routes.path("/admin/settings"))
      |> assign(:project_title, Settings.get_project_title())
      |> assign(
        :current_path,
        Routes.path("/admin/settings/console", locale: socket.assigns.current_locale_base)
      )
      |> assign(:console_url, ConsoleAgent.default_console_url())
      |> assign(:busy, false)
      |> assign_link()

    {:ok, socket}
  end

  def handle_params(params, _url, %{assigns: %{live_action: :callback}} = socket) do
    if connected?(socket),
      do: {:noreply, finish_callback(socket, params)},
      else: {:noreply, socket}
  end

  def handle_params(_params, _url, socket), do: {:noreply, socket}

  defp finish_callback(socket, %{"error" => _}) do
    socket
    |> put_flash(:error, gettext("The console did not approve the link."))
    |> push_patch(to: socket.assigns.current_path)
  end

  defp finish_callback(socket, %{"state" => state, "code" => code})
       when is_binary(state) and is_binary(code) do
    case ConsoleAgent.complete_linking(state, code, %{uuid: Actor.uuid(socket)}) do
      {:ok, _link} ->
        socket
        |> put_flash(:info, gettext("Check the details below, then confirm the link."))
        |> assign_link()
        |> push_patch(to: socket.assigns.current_path)

      {:error, reason} ->
        socket
        |> put_flash(:error, error_text(reason))
        |> assign_link()
        |> push_patch(to: socket.assigns.current_path)
    end
  end

  defp finish_callback(socket, _params),
    do: push_patch(socket, to: socket.assigns.current_path)

  def handle_event("connect", %{"console_url" => url}, socket) do
    case ConsoleAgent.start_linking(url, %{uuid: Actor.uuid(socket)}) do
      {:ok, _link, redirect_url} ->
        {:noreply, redirect(socket, external: redirect_url)}

      {:error, :invalid_url} ->
        {:noreply,
         socket
         |> assign(:console_url, url)
         |> put_flash(:error, gettext("Enter the console's address, starting with https://."))}

      {:error, reason} when reason in [:no_console, :console_off, :protocol_mismatch] ->
        {:noreply,
         socket
         |> assign(:console_url, url)
         |> put_flash(:error, probe_error_text(reason, url))}

      {:error, :already_linked} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext("This site is already linked. Forget that link before connecting another.")
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("Could not start linking."))}
    end
  end

  def handle_event("confirm", _params, socket) do
    with_link(socket, fn link ->
      case ConsoleAgent.confirm_linking(link) do
        {:ok, _} -> {:info, gettext("Linked. This site now checks in with the console.")}
        {:error, reason} -> {:error, error_text(reason)}
      end
    end)
  end

  def handle_event("decline", _params, socket) do
    with_link(socket, fn link ->
      :ok = ConsoleAgent.forget(link)
      {:info, gettext("Linking cancelled.")}
    end)
  end

  def handle_event("forget", _params, socket) do
    with_link(socket, fn link ->
      :ok = ConsoleAgent.forget(link)
      {:info, gettext("This site is no longer linked to the console.")}
    end)
  end

  def handle_event("pause", _params, socket) do
    with_link(socket, fn link ->
      case ConsoleAgent.pause(link) do
        {:ok, _} -> {:info, gettext("Check-ins paused.")}
        {:error, _} -> {:error, gettext("Only a link that checks in can be paused.")}
      end
    end)
  end

  def handle_event("resume", _params, socket) do
    with_link(socket, fn link ->
      case ConsoleAgent.resume(link) do
        {:ok, _} -> {:info, gettext("Check-ins resumed.")}
        {:error, _} -> {:error, gettext("This link can't be resumed.")}
      end
    end)
  end

  def handle_event("check_now", _params, socket) do
    with_link(socket, fn link ->
      case CheckInWorker.run_now(link) do
        {:ok, _} -> {:info, gettext("Checked in.")}
        {:error, reason} -> {:error, error_text(reason)}
      end
    end)
  end

  def handle_event("toggle_always", params, socket) do
    on? = params["value"] in ["on", "true"]

    with_link(socket, fn link ->
      case Live.set_always_connected(link, on?) do
        {:ok, _} ->
          {:info,
           if(on?,
             do: gettext("This site now keeps a connection to the console open."),
             else: gettext("The connection opens only while someone is looking.")
           )}

        {:error, _} ->
          {:error, gettext("That didn't work. Try again.")}
      end
    end)
  end

  def handle_event("toggle_item", %{"key" => key} = params, socket) do
    on? = params["value"] in ["on", "true"]

    with_link(socket, fn link ->
      case Items.set_enabled(link, key, on?) do
        {:ok, _} -> {:info, if(on?, do: gettext("Shared."), else: gettext("No longer shared."))}
        {:error, :too_many_items} -> {:error, too_many_items()}
        {:error, _} -> {:error, gettext("That item can't be shared.")}
      end
    end)
  end

  # The host application's items, all at once, except those carrying personal data (each of
  # those is switched on by itself, past its warning).
  def handle_event("enable_all_app", _params, socket) do
    with_link(socket, fn link ->
      keys =
        for %{source: "app", personal_data: false, key: key} <- Items.declared(),
            not Items.enabled?(link, key),
            do: key

      result =
        Enum.reduce_while(keys, 0, fn key, n ->
          case Items.set_enabled(link, key, true) do
            {:ok, _} -> {:cont, n + 1}
            {:error, :too_many_items} -> {:halt, {:full, n}}
            {:error, _} -> {:cont, n}
          end
        end)

      case result do
        {:full, _n} ->
          {:error, too_many_items()}

        n ->
          {:info, gettext("Items shared: %{count}.", count: n)}
      end
    end)
  end

  # Notices (`ConsoleAgent.notify/2`): off until switched on here, per link.
  def handle_event("toggle_notices", params, socket) do
    on? = params["value"] in ["on", "true"]

    with_link(socket, fn link ->
      case Notices.set_sharing(link, on?) do
        {:ok, _} ->
          {:info,
           if(on?,
             do: gettext("This site's notices go to the console."),
             else: gettext("Notices are no longer sent.")
           )}

        {:error, _} ->
          {:error, gettext("Could not save. Try again.")}
      end
    end)
  end

  def handle_event("discard_notices", _params, socket) do
    with_link(socket, fn link ->
      case Notices.discard(link) do
        {:ok, _} -> {:info, gettext("Waiting notices discarded.")}
        {:error, _} -> {:error, gettext("Could not save. Try again.")}
      end
    end)
  end

  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign_link(socket)}
  end

  defp too_many_items do
    gettext("A console accepts up to %{count} shared items. Switch one off first.",
      count: Items.max_enabled()
    )
  end

  # Re-reads the link the event is about (the page may be stale) and reports.
  # Acts only on the link the page shows, in the state it shows: if another admin replaced
  # it or moved it on (confirmed, cancelled) meanwhile, the page shows the new state instead.
  defp with_link(socket, fun) do
    shown = socket.assigns[:link]

    case ConsoleAgent.current_link() do
      nil ->
        socket =
          if shown,
            do: put_flash(socket, :error, gettext("The link changed meanwhile. Check it again.")),
            else: socket

        {:noreply, assign_link(socket)}

      link when is_nil(shown) or link.uuid != shown.uuid or link.status != shown.status ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("The link changed meanwhile. Check it again."))
         |> assign_link()}

      link ->
        socket =
          case fun.(link) do
            {:info, msg} -> put_flash(socket, :info, msg)
            {:error, msg} -> put_flash(socket, :error, msg)
          end

        {:noreply, assign_link(socket)}
    end
  end

  defp assign_link(socket) do
    link = ConsoleAgent.current_link()

    socket
    |> assign(:link, link)
    |> assign(:key_readable, link && match?({:ok, _}, ConsoleAgent.private_key(link)))
    |> assign(:moved, link && link.status == "active" && ConsoleAgent.moved?(link))
    |> assign(:items, items_for(link))
    |> assign(:host_status, Items.host_status())
    |> assign(:notices, link && notices_for(link))
  end

  defp notices_for(link) do
    waiting = Notices.waiting(link)

    %{
      on: Notices.sharing?(link),
      supported: Notices.supported?(link),
      unsupported: Notices.unsupported?(link),
      waiting: length(waiting),
      oldest: waiting |> List.first() |> then(&(&1 && parse_at(&1["at"]))),
      delivered: Notices.delivered(link),
      refused: Notices.refused(link)
    }
  end

  defp parse_at(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp parse_at(_), do: nil

  defp items_for(%{status: status} = link) when status in ["active", "paused"] do
    enabled = Items.enabled_keys(link)

    Items.declared()
    |> Enum.map(&Map.put(&1, :on, &1.key in enabled))
    |> Enum.group_by(& &1.source)
    # PhoenixKit first, then the host application's own, then modules by key.
    |> Enum.sort_by(fn
      {"core", _} -> {0, ""}
      {"app", _} -> {1, ""}
      {source, _} -> {2, source}
    end)
  end

  defp items_for(_link), do: []

  defp kind_label(:stat), do: gettext("number")
  defp kind_label(:status), do: gettext("status")
  defp kind_label(:key_values), do: gettext("list")
  defp kind_label(:series), do: gettext("chart")
  defp kind_label(:table), do: gettext("table")
  defp kind_label(:report), do: gettext("report, on request")
  defp kind_label(_kind), do: gettext("other")

  defp every_label(:check_in), do: gettext("every check-in")
  defp every_label(:hourly), do: gettext("hourly")
  defp every_label(:daily), do: gettext("daily")

  # Core's own item titles and descriptions are in this kit's catalogue
  # (`PhoenixKit.ConsoleAgent.CoreItems`); a module's are shown as it wrote them.
  defp item_text(%{source: "core"}, text) when is_binary(text),
    do: Gettext.gettext(PhoenixKitWeb.Gettext, text)

  defp item_text(_item, text), do: text

  defp source_label("core"), do: "PhoenixKit"
  defp source_label("app"), do: gettext("Custom (this app)")

  # A module's own name ("Web Analytics"), not its key ("web_analytics").
  defp source_label(key) do
    case PhoenixKit.ModuleRegistry.get_by_key(key) do
      mod when is_atom(mod) and not is_nil(mod) ->
        if function_exported?(mod, :module_name, 0), do: mod.module_name(), else: humanize(key)

      _ ->
        humanize(key)
    end
  rescue
    _ -> humanize(key)
  end

  defp host_failure_text({:error, :not_loaded}),
    do: gettext("the module can't be loaded, or has no console_items/0")

  defp host_failure_text({:error, :invalid_config}), do: gettext("the setting isn't a module")

  defp host_failure_text({:error, :not_a_list}),
    do: gettext("its console_items/0 didn't return a list")

  defp host_failure_text(_), do: gettext("its console_items/0 raised an error")

  defp humanize(key), do: key |> String.replace("_", " ") |> String.capitalize()

  defp probe_error_text(reason, url) do
    address =
      case ConsoleAgent.normalize_console_url(url) do
        {:ok, origin} -> origin |> String.replace_prefix("https://", "")
        _ -> url
      end

    case reason do
      :no_console ->
        gettext(
          "No PhoenixKit Console answers at %{address} (yet). Check the address, or try again later.",
          address: address
        )

      :console_off ->
        gettext("The console at %{address} is switched off right now. Try again later.",
          address: address
        )

      :protocol_mismatch ->
        gettext(
          "The console at %{address} speaks a newer protocol than this site. Update PhoenixKit, then connect again.",
          address: address
        )
    end
  end

  defp error_text(:unknown_state),
    do: gettext("This linking request is unknown or already used. Start again.")

  defp error_text(:other_user),
    do: gettext("This linking request was started by another admin.")

  defp error_text(:expired), do: gettext("This linking request expired. Start again.")
  defp error_text(:key_unreadable), do: key_unreadable_text()
  defp error_text(:revoked), do: gettext("The console revoked this link.")
  defp error_text(:not_active), do: gettext("This link isn't checking in. Resume it first.")
  defp error_text(:busy), do: gettext("A check-in is running right now. Try again in a moment.")
  defp error_text(:gone), do: gettext("This link was changed meanwhile. Reload the page.")
  defp error_text(:forked), do: forked_text()
  defp error_text(:quarantined), do: quarantined_text()

  defp error_text({:console_refused, reason}),
    do: gettext("The console refused: %{reason}", reason: reason)

  defp error_text({:refused, reason}),
    do: gettext("The console refused: %{reason}", reason: reason)

  defp error_text({:transport, _}), do: gettext("The console could not be reached.")

  defp error_text({:http_status, status}),
    do: gettext("The console answered with HTTP %{status}.", status: status)

  defp error_text(_), do: gettext("Something went wrong talking to the console.")

  defp key_unreadable_text,
    do:
      gettext(
        "This site's console key can't be read: the encryption key changed, or this database came from another environment. Restore the key, or forget the link and link again."
      )

  defp forked_text,
    do:
      gettext(
        "The console saw another copy of this site (a database copied to another server) check in with this link. Nothing more is sent until the console's owner decides which copy to keep."
      )

  defp quarantined_text,
    do:
      gettext(
        "The console saw this site come back with an older state, as after a restore from backup. The console's owner has to confirm it before it counts again."
      )

  defp link_badge(assigns) do
    ~H"""
    <span class={["badge", badge_class(@link)]}>{status_label(@link)}</span>
    """
  end

  defp live_now?(%{live_lease_until: %DateTime{} = until}),
    do: DateTime.compare(until, DateTime.utc_now()) == :gt

  defp live_now?(_link), do: false

  defp badge_class(%{status: "active", last_reply_status: "ok"}), do: "badge-success"
  defp badge_class(%{status: "active", last_reply_status: nil}), do: "badge-info"
  defp badge_class(%{status: "active"}), do: "badge-warning"
  defp badge_class(%{status: "paused"}), do: "badge-ghost"
  defp badge_class(_), do: "badge-info"

  defp status_label(%{status: "active", last_reply_status: "ok"}), do: gettext("Connected")

  defp status_label(%{status: "active", last_reply_status: "forked"}),
    do: gettext("Copy detected")

  defp status_label(%{status: "active", last_reply_status: "quarantined"}),
    do: gettext("Awaiting the owner")

  defp status_label(%{status: "active", last_reply_status: "error"}), do: gettext("Not reaching")
  defp status_label(%{status: "active"}), do: gettext("Starting")
  defp status_label(%{status: "paused", last_reply_status: "revoked"}), do: gettext("Revoked")

  defp status_label(%{status: "paused"}), do: gettext("Paused")
  defp status_label(%{status: "awaiting_confirmation"}), do: gettext("Waiting for you")
  defp status_label(_), do: gettext("Linking")

  defp when_text(nil), do: "—"
  defp when_text(%DateTime{} = dt), do: DateUtils.format_datetime_full_with_user_format(dt)

  defp refused_text("blocked"), do: gettext("the console's owner blocks notices from this site")
  defp refused_text("invalid"), do: gettext("not a valid notice")
  defp refused_text(_other), do: gettext("refused")

  def render(assigns) do
    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      current_host={assigns[:url_host]}
      page_title={@page_title}
      page_subtitle={@page_subtitle}
      page_section={@page_section}
      page_section_path={@page_section_path}
      current_path={@current_path}
      project_title={@project_title}
    >
      <div class="container flex flex-col mx-auto px-4 py-6">
        <div class="w-full max-w-3xl mx-auto flex flex-col gap-6">
          <%= cond do %>
            <% is_nil(@link) or @link.status == "enrolling" -> %>
              <.form_section
                id="console-connect"
                title={gettext("Connect to a console")}
                icon="hero-link"
                body_class="gap-4"
              >
                <div :if={!@encrypted?} class="alert alert-warning text-sm" id="console-plaintext">
                  {gettext(
                    "Encryption is off on this site, so the key this site signs with is stored in the database as it is: anyone with a copy of the database can act as this site towards the console. Turn encryption on first (see Integrations)."
                  )}
                </div>
                <p class="text-sm text-base-content/70">
                  {gettext(
                    "A console shows this site next to your other PhoenixKit sites. When linked, this site sends only a heartbeat: that it is up, its address, its name and its PhoenixKit version. Anything more you switch on here, item by item."
                  )}
                </p>
                <form id="console-connect-form" phx-submit="connect" class="flex flex-col gap-3">
                  <label class="form-control">
                    <span class="label-text mb-1">{gettext("Console address")}</span>
                    <input
                      type="text"
                      name="console_url"
                      value={@console_url}
                      class="input input-bordered w-full"
                      autocomplete="off"
                      spellcheck="false"
                    />
                  </label>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "phoenixkit.eu is the default. Anyone can run their own console: enter its address instead."
                    )}
                  </p>
                  <div>
                    <%!-- The check before linking asks the address twice and may wait
                         on a host that does not answer: without this the page showed
                         nothing meanwhile, and each further click queued another check. --%>
                    <button
                      type="submit"
                      class="btn btn-primary"
                      phx-disable-with={gettext("Checking…")}
                    >
                      <.icon name="hero-link" class="w-4 h-4" /> {gettext("Connect")}
                    </button>
                  </div>
                </form>
                <p :if={@link} class="text-xs text-base-content/60">
                  {gettext(
                    "A linking request to %{console} is open. Connect again to start over.",
                    console: @link.console_url
                  )}
                </p>
              </.form_section>
            <% @link.status == "awaiting_confirmation" -> %>
              <.form_section
                id="console-confirm"
                title={gettext("Confirm the link")}
                icon="hero-shield-check"
                class="border border-warning"
                body_class="gap-4"
              >
                <p class="text-sm text-base-content/70">
                  {gettext(
                    "Check that this is the console and organization you meant. The key fingerprint is shown on the console's site page too."
                  )}
                </p>
                <dl class="grid grid-cols-[max-content_1fr] gap-x-6 gap-y-2 text-sm">
                  <dt class="text-base-content/60">{gettext("Console")}</dt>
                  <dd class="font-medium break-all">
                    {@link.console_name || @link.console_url}
                    <span class="text-base-content/60">({@link.console_url})</span>
                  </dd>
                  <dt class="text-base-content/60">{gettext("Organization")}</dt>
                  <dd>{@link.org_name || "—"}</dd>
                  <dt class="text-base-content/60">{gettext("Console key")}</dt>
                  <dd class="font-mono text-xs break-all">
                    {ConsoleAgent.console_fingerprint(@link)}
                  </dd>
                  <dt class="text-base-content/60">{gettext("This site's key")}</dt>
                  <dd class="font-mono text-xs break-all">{ConsoleAgent.fingerprint(@link)}</dd>
                </dl>
                <div class="flex gap-2">
                  <button type="button" phx-click="confirm" class="btn btn-primary">
                    {gettext("Confirm and link")}
                  </button>
                  <button type="button" phx-click="decline" class="btn btn-ghost">
                    {gettext("Cancel")}
                  </button>
                </div>
              </.form_section>
            <% true -> %>
              <.form_section
                id="console-linked"
                title={@link.console_name || @link.console_url}
                icon="hero-signal"
                body_class="gap-4"
                wrap_actions
              >
                <:actions><.link_badge link={@link} /></:actions>

                <div :if={!@key_readable} class="alert alert-error text-sm">
                  {key_unreadable_text()}
                </div>
                <div :if={@link.last_reply_status == "forked"} class="alert alert-warning text-sm">
                  {forked_text()}
                </div>
                <div
                  :if={@link.last_reply_status == "quarantined"}
                  class="alert alert-warning text-sm"
                >
                  {quarantined_text()}
                </div>
                <div :if={@link.last_reply_status == "revoked"} class="alert alert-warning text-sm">
                  {gettext(
                    "The console revoked this link. Its key is kept here until you forget the link."
                  )}
                </div>
                <div :if={@moved} class="alert alert-info text-sm">
                  {gettext(
                    "This site now answers at %{now}, but was linked as %{bound}. Check-ins keep reporting the linked address; to link the new address, forget the link and connect again.",
                    now: ConsoleAgent.site_url(),
                    bound: @link.bound_url
                  )}
                </div>

                <dl class="grid grid-cols-[max-content_1fr] gap-x-6 gap-y-2 text-sm">
                  <dt class="text-base-content/60">{gettext("Console")}</dt>
                  <dd class="break-all">{@link.console_url}</dd>
                  <dt class="text-base-content/60">{gettext("Organization")}</dt>
                  <dd>{@link.org_name || "—"}</dd>
                  <dt class="text-base-content/60">{gettext("Linked as")}</dt>
                  <dd class="break-all">{@link.bound_url}</dd>
                  <dt class="text-base-content/60">{gettext("Last check-in")}</dt>
                  <dd>{when_text(@link.last_check_in_at)}</dd>
                  <dt class="text-base-content/60">{gettext("Last success")}</dt>
                  <dd>{when_text(@link.last_success_at)}</dd>
                  <dt :if={@link.status == "active"} class="text-base-content/60">
                    {gettext("Next check-in")}
                  </dt>
                  <dd :if={@link.status == "active"}>{when_text(@link.next_due_at)}</dd>
                  <dt :if={@link.last_error} class="text-base-content/60">
                    {gettext("Last error")}
                  </dt>
                  <dd :if={@link.last_error} class="text-error">{@link.last_error}</dd>
                  <dt class="text-base-content/60">{gettext("Console key")}</dt>
                  <dd class="font-mono text-xs break-all">
                    {ConsoleAgent.console_fingerprint(@link)}
                  </dd>
                  <dt class="text-base-content/60">{gettext("This site's key")}</dt>
                  <dd class="font-mono text-xs break-all">{ConsoleAgent.fingerprint(@link)}</dd>
                </dl>

                <p class="text-xs text-base-content/60">
                  {gettext(
                    "Always shared with this console: a heartbeat (that the site is up, its address, its name and its PhoenixKit version)."
                  )}
                </p>

                <div
                  :if={@link.status == "active"}
                  class="flex flex-col gap-2 border-t border-base-300 pt-3"
                  id="console-live"
                >
                  <div class="flex items-center gap-2 text-sm">
                    <span class="font-medium">{gettext("Live view")}</span>
                    <span :if={live_now?(@link)} class="badge badge-success badge-sm">
                      {gettext("Connected")}
                    </span>
                    <span :if={not live_now?(@link)} class="badge badge-ghost badge-sm">
                      {gettext("Not connected")}
                    </span>
                  </div>
                  <p class="text-xs text-base-content/60">
                    {gettext(
                      "While someone looks at this site in the console, it sends the items it shares at every check-in every few seconds, over a connection it opens itself. Reports switched on here are sent over it too, when the console asks for them."
                    )}
                  </p>
                  <div
                    :if={Map.get(@link.settings || %{}, "console_suggests_always") == true}
                    class="alert alert-info text-sm"
                    id="console-live-suggestion"
                  >
                    <.icon name="hero-information-circle" class="w-5 h-5" />
                    <span>
                      {gettext(
                        "The console can't start live view on this site by itself: this site's address isn't https, or the console's wake-up calls don't reach it (a firewall, a private network or a password in front of it). Keeping a connection open makes live view work; it costs one idle connection."
                      )}
                    </span>
                  </div>
                  <form phx-change="toggle_always" id="console-always-form">
                    <label class="label cursor-pointer justify-start gap-3">
                      <input
                        type="checkbox"
                        name="value"
                        value="on"
                        class="toggle toggle-primary toggle-sm"
                        checked={Live.always_connected?(@link)}
                      />
                      <span class="label-text">{gettext("Always stay connected")}</span>
                    </label>
                  </form>
                </div>

                <div class="flex gap-2 flex-wrap">
                  <button
                    :if={@link.status == "active"}
                    type="button"
                    phx-click="check_now"
                    class="btn btn-sm"
                  >
                    <.icon name="hero-arrow-path" class="w-4 h-4" /> {gettext("Check in now")}
                  </button>
                  <button
                    :if={@link.status == "active"}
                    type="button"
                    phx-click="pause"
                    class="btn btn-sm btn-ghost"
                  >
                    {gettext("Pause")}
                  </button>
                  <button
                    :if={@link.status == "paused" and @link.last_reply_status != "revoked"}
                    type="button"
                    phx-click="resume"
                    class="btn btn-sm"
                  >
                    {gettext("Resume")}
                  </button>
                  <button
                    type="button"
                    phx-click="forget"
                    {confirm_attrs(
                      gettext(
                        "The site stops reporting and its key is deleted. Linking again creates a new key."
                      ),
                      title: gettext("Forget this link?"),
                      label: gettext("Forget link"),
                      danger: true
                    )}
                    class="btn btn-sm btn-error btn-outline ml-auto"
                  >
                    {gettext("Forget link")}
                  </button>
                </div>
              </.form_section>

              <.form_section
                id="console-items"
                title={gettext("What this site shares")}
                icon="hero-share"
                body_class="gap-4"
              >
                <p class="text-sm text-base-content/70">
                  {gettext(
                    "Everything here is off until you switch it on. Switching an item off tells the console to delete what it holds of it."
                  )}
                </p>

                <div
                  :if={@host_status != :ok}
                  class="alert alert-warning text-sm"
                  id="console-host-failed"
                  role="status"
                >
                  <.icon name="hero-exclamation-triangle" class="w-5 h-5" />
                  <span>
                    {gettext(
                      "This app's own console items (config :phoenix_kit, console_items) could not be read: %{reason}. Until that is fixed, check-ins send only the heartbeat, so the console keeps what it has and nothing is updated.",
                      reason: host_failure_text(@host_status)
                    )}
                  </span>
                </div>
                <div :for={{source, items} <- @items} class="flex flex-col gap-2">
                  <div class="flex items-center gap-2">
                    <h3 class="text-sm font-semibold">{source_label(source)}</h3>
                    <button
                      :if={source == "app"}
                      type="button"
                      phx-click="enable_all_app"
                      class="btn btn-xs btn-ghost ml-auto"
                      id="console-enable-all-app"
                    >
                      {gettext("Turn on all (except personal data)")}
                    </button>
                  </div>
                  <div class="rounded-box border border-base-300 divide-y divide-base-200">
                    <label
                      :for={item <- items}
                      class="flex items-center gap-4 px-4 py-3 cursor-pointer hover:bg-base-200/40"
                      id={"console-item-" <> String.replace(item.key, ".", "-")}
                    >
                      <span class="flex min-w-0 flex-1 flex-col gap-0.5">
                        <span class="text-sm font-medium">{item_text(item, item.title)}</span>
                        <span :if={item.description} class="text-xs text-base-content/60">
                          {item_text(item, item.description)}
                        </span>
                        <span class="flex gap-1 flex-wrap mt-1">
                          <span class="badge badge-ghost badge-xs">{kind_label(item.kind)}</span>
                          <span :if={item.kind != :report} class="badge badge-ghost badge-xs">
                            {every_label(item.every)}
                          </span>
                          <span :if={item.personal_data} class="badge badge-warning badge-xs">
                            {gettext("personal data")}
                          </span>
                        </span>
                      </span>
                      <input
                        type="checkbox"
                        class="toggle toggle-primary toggle-sm shrink-0"
                        checked={item.on}
                        phx-click="toggle_item"
                        phx-value-key={item.key}
                        phx-value-value={if(item.on, do: "off", else: "on")}
                      />
                    </label>
                  </div>
                </div>
              </.form_section>

              <.form_section
                :if={@notices}
                id="console-notices"
                title={gettext("Notices")}
                icon="hero-bell-alert"
                body_class="gap-4"
              >
                <p class="text-sm text-base-content/70">
                  {gettext(
                    "This app's code can tell the console that something happened (PhoenixKit.ConsoleAgent.notify/2), and the console tells its people. Off until you switch it on: until then nothing is sent or kept."
                  )}
                </p>
                <label
                  class="flex items-center gap-4 cursor-pointer"
                  id="console-notices-switch"
                >
                  <span class="flex-1 text-sm font-medium">
                    {gettext("Send this site's notices to the console")}
                  </span>
                  <input
                    type="checkbox"
                    class="toggle toggle-primary toggle-sm shrink-0"
                    checked={@notices.on}
                    phx-click="toggle_notices"
                    phx-value-value={if(@notices.on, do: "off", else: "on")}
                  />
                </label>
                <div
                  :if={@notices.on and @notices.unsupported}
                  class="alert alert-info text-sm"
                  id="console-notices-unsupported"
                  role="status"
                >
                  <.icon name="hero-bell-slash" class="w-5 h-5" />
                  <span>
                    {gettext(
                      "This console doesn't accept notices. Nothing is sent to it, and notify/2 answers {:error, :console_unsupported}."
                    )}
                  </span>
                </div>
                <dl
                  class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm"
                  id="console-notices-status"
                >
                  <dt class="text-base-content/60">{gettext("Waiting")}</dt>
                  <dd>
                    {@notices.waiting}
                    <span :if={@notices.oldest} class="text-base-content/60">
                      · {gettext("oldest from %{when}", when: when_text(@notices.oldest))}
                    </span>
                  </dd>
                  <dt class="text-base-content/60">{gettext("Delivered")}</dt>
                  <dd>{@notices.delivered}</dd>
                </dl>
                <div
                  :if={@notices.refused != []}
                  class="flex flex-col gap-1"
                  id="console-notices-refused"
                >
                  <h3 class="text-sm font-semibold">{gettext("Refused by the console")}</h3>
                  <ul class="text-xs text-base-content/70">
                    <li :for={r <- @notices.refused}>
                      <code>{r["key"]}</code> · {refused_text(r["reason"])}
                    </li>
                  </ul>
                </div>
                <div :if={@notices.waiting > 0}>
                  <button
                    type="button"
                    phx-click="discard_notices"
                    data-confirm={
                      gettext("Discard the notices waiting for the console? They are not sent.")
                    }
                    class="btn btn-sm btn-ghost"
                    id="console-notices-discard"
                  >
                    {gettext("Discard waiting notices")}
                  </button>
                </div>
              </.form_section>
          <% end %>
        </div>
      </div>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end
end
