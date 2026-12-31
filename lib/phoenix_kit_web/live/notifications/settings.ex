defmodule PhoenixKitWeb.Live.Notifications.Settings do
  @moduledoc """
  "My Settings" — the current user's notification preferences.

  The page is a single matrix: each notification type/sub-type is a row, and the
  **columns are the destinations** — In-app (the website inbox) and Email are
  always present (Email uses the account address, no setup), plus one column per
  additional channel (Telegram, …). A channel that needs connecting shows a
  **Connect** link in its header (`Channel.connect_path/0`) and disabled cells
  until it's linked. Destinations are independent — a type can go to Email but
  not the inbox, etc.

  Each row names what it covers: its label, its description and, when the type
  declares one, an `example` ("“Fit the doors” is marked “Can be started”"),
  so a reader can tell which line sent a notification. Every row has an anchor
  (`notif-<key>`); a notification's "why you got this" line links to it.

  **Every switch saves when it is flipped** and the page says so ("Saved"): the
  matrix is drawn from what is stored, never from a draft. (It used to keep a
  draft until a Save button, and drew the channel columns from what was
  stored: a channel switch flipped back as soon as the page redrew — the boss,
  2026-11-18, "when you initially flip a toggle, it just untoggles".)

  Each type also has an **Aggregate** control opening a popup where the delivery
  cadence per push channel is chosen (Immediate / Hourly / 12h / Daily / Weekly)
  — so "1,432 likes/hour" becomes one hourly summary instead of a flood.

  In-app routing lives in `notification_preferences`; per-channel routing +
  cadence live in `notification_channel:<key>`. Access is gated by the base
  `notifications` permission; the scope's user is always the subject.
  """
  use PhoenixKitWeb, :live_view

  alias Phoenix.LiveView.JS
  alias PhoenixKit.Notifications.ChannelConfig
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Prefs
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes

  @impl true
  def mount(_params, _session, socket) do
    user = Scope.user(socket.assigns[:phoenix_kit_current_scope])

    {:ok,
     socket
     |> assign(:page_title, gettext("My Settings"))
     |> assign(:project_title, Settings.get_project_title())
     |> assign(:url_path, Routes.path("/admin/notifications/settings"))
     |> assign(:types, Types.shown(socket.assigns[:phoenix_kit_current_scope]))
     |> assign(:channels, Channels.shown())
     |> assign(:modal, nil)
     |> assign(:saved_at, nil)
     |> assign(:save_failed, false)
     |> assign_user(user)}
  end

  # ── Type-matrix events ─────────────────────────────────────────────────

  # A switch flipped: saved at once, and the page redrawn from what was
  # stored. `save` is the same for a submitted form (Enter, no JS).
  @impl true
  def handle_event(event, params, socket) when event in ["form_changed", "save"] do
    user = socket.assigns.user
    params = only_target(params)
    keys = Types.pref_keys(socket.assigns.types)

    with {:ok, user} <-
           save_in_app(user, params["notification_prefs"] || %{}, keys),
         {:ok, user} <- save_channel_types(user, params["notification_channel"] || %{}, keys) do
      {:noreply,
       socket
       |> assign_user(user)
       |> assign(saved_at: DateTime.utc_now(), save_failed: false)}
    else
      _ ->
        # Redrawn from what is stored, so the switch shows the truth.
        {:noreply,
         socket
         |> assign_user(Auth.get_user(user.uuid) || user)
         |> assign(save_failed: true)}
    end
  end

  # A channel a permanent delivery failure switched off (`DeliveryWorker`),
  # turned back on by its person.
  def handle_event("reenable_channel", %{"channel" => channel_key}, socket)
      when is_binary(channel_key) do
    user = Auth.get_user(socket.assigns.user.uuid) || socket.assigns.user

    with true <- channel_key in shown_channel_keys(),
         %{} = existing when map_size(existing) > 0 <-
           ChannelConfig.for_channel(user, channel_key),
         {:ok, user} <-
           ChannelConfig.update(user, channel_key, &clear_soft_disable/1) do
      {:noreply,
       socket
       |> assign_user(user)
       |> assign(saved_at: DateTime.utc_now(), save_failed: false)}
    else
      _ -> {:noreply, assign(socket, save_failed: true)}
    end
  end

  def handle_event("reenable_channel", _params, socket), do: {:noreply, socket}

  # ── Modals ──────────────────────────────────────────────────────────────

  def handle_event("open_aggregate", %{"type" => type_key}, socket) when is_binary(type_key),
    do: {:noreply, assign(socket, :modal, {:aggregate, type_key})}

  def handle_event("open_aggregate", _params, socket), do: {:noreply, socket}

  def handle_event("close_modal", _params, socket), do: {:noreply, assign(socket, :modal, nil)}

  def handle_event("save_cadences", params, socket) do
    user = socket.assigns.user

    result =
      params["cadence"]
      |> known_channel_params(cadence_mode_keys())
      |> Enum.reduce_while({:ok, user}, fn {channel_key, leaf_map}, {:ok, u} ->
        cadences =
          leaf_map
          |> known_type_params(Types.pref_keys(socket.assigns.types))
          |> Map.new(fn {leaf, c} -> {leaf, sanitize_cadence(c)} end)

        case ChannelConfig.update(u, channel_key, fn config ->
               Map.put(config, "cadences", Map.merge(config["cadences"] || %{}, cadences))
             end) do
          {:ok, updated} -> {:cont, {:ok, updated}}
          error -> {:halt, error}
        end
      end)

    case result do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign_user(user)
         |> assign(:modal, nil)
         |> put_flash(:info, gettext("Aggregation updated."))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Could not update aggregation."))}
    end
  end

  # ── Internals ────────────────────────────────────────────────────────

  # A change event saves the ONE switch that was flipped (`_target`), never
  # the whole form: a second tab still showing an older state would
  # otherwise write it back over what the first tab saved since.
  defp only_target(%{"_target" => ["notification_prefs", key]} = params) when is_binary(key) do
    raw = if is_map(params["notification_prefs"]), do: params["notification_prefs"], else: %{}
    %{"notification_prefs" => Map.take(raw, [key])}
  end

  defp only_target(%{"_target" => ["notification_channel", channel, "types", key]} = params)
       when is_binary(channel) and is_binary(key) do
    value =
      with %{} = channels <- params["notification_channel"],
           %{} = cfg <- channels[channel],
           %{} = types <- cfg["types"] do
        types[key]
      else
        _ -> nil
      end

    %{"notification_channel" => %{channel => %{"types" => %{key => value}}}}
  end

  defp only_target(%{"_target" => _} = _params), do: %{}
  defp only_target(params), do: params

  # Only the keys posted, merged over what is stored now (`Prefs.merge/2`
  # reads the user's current preferences under a row lock): a key this page did
  # not post is never written from its own, possibly older, copy.
  defp save_in_app(user, raw, keys) when is_map(raw) do
    prefs =
      for key <- keys,
          value = Map.get(raw, key),
          value in ["true", "false"],
          into: %{},
          do: {key, value == "true"}

    if prefs == %{}, do: {:ok, user}, else: Prefs.merge(user, prefs)
  end

  defp save_in_app(user, _raw, _keys), do: {:ok, user}

  defp save_channel_types(user, channel_params, keys) do
    channel_params
    |> known_channel_params(shown_channel_keys())
    |> Enum.reduce_while({:ok, user}, fn {channel_key, cfg}, {:ok, acc_user} ->
      new_types =
        case is_map(cfg) && cfg["types"] do
          %{} = types ->
            types |> known_type_params(keys) |> Map.new(fn {k, v} -> {k, v == "true"} end)

          _ ->
            %{}
        end

      # Ticking a type on a channel that a permanent failure switched off is
      # asking for it again: the switch-off goes with the save. Unticking one,
      # or a whole-form save that leaves the ticked ones as they were, is not,
      # so the pause stays.
      merge = &merge_channel_types(&1, new_types, channel_key)

      case ChannelConfig.update(acc_user, channel_key, merge) do
        {:ok, updated} -> {:cont, {:ok, updated}}
        error -> {:halt, error}
      end
    end)
  end

  # "Newly" is against what was in force, not what was stored: a type that is on
  # by its own default (`channel_defaults`) has no stored value.
  defp merge_channel_types(config, new_types, channel_key) do
    stored = config["types"] || %{}

    newly_ticked? =
      Enum.any?(new_types, fn {type, on?} ->
        on? and not ChannelConfig.type_enabled?(config, type, channel_key)
      end)

    config = Map.put(config, "types", Map.merge(stored, new_types))
    if newly_ticked?, do: clear_soft_disable(config), else: config
  end

  defp channel_paused?(configs, key),
    do: not ChannelConfig.enabled?(Map.get(configs, key, %{}))

  defp paused_reason(configs, key), do: get_in(configs, [key, "disabled_reason"]) || "?"

  defp clear_soft_disable(config) do
    if ChannelConfig.enabled?(config),
      do: config,
      else: config |> Map.put("enabled", true) |> Map.drop(["status", "disabled_reason"])
  end

  # Form params name their own keys, so both the channel and the type key are
  # attacker-controlled on a crafted event. Anything not in the live registry is
  # dropped rather than persisted — otherwise a hand-rolled submit writes
  # arbitrary `notification_channel:<key>` blobs (and arbitrary type/cadence
  # entries inside them) into the user's `custom_fields` JSONB forever.
  defp known_channel_params(params, allowed) when is_map(params),
    do: Map.take(params, allowed)

  defp known_channel_params(_params, _allowed), do: %{}

  defp known_type_params(params, keys) when is_map(params), do: Map.take(params, keys)

  defp known_type_params(_params, _keys), do: %{}

  # The channel keys this page may write: the SHOWN set, never a disabled
  # module's channel — a crafted event would otherwise persist its
  # `notification_channel:<key>` blob, which becomes live routing config
  # (`enabled?` defaults true) if the module is ever re-enabled. The type keys
  # are filtered by the shown set the same way (`Types.shown/1` at mount).
  defp shown_channel_keys, do: Enum.map(Channels.shown(), & &1.key())

  # Cadence is set per delivery MODE: the synthetic in-app inbox plus the shown
  # channels (`aggregate_body/1` offers the active ones; the save filter is
  # their superset, and never a disabled module's channel).
  defp cadence_mode_keys, do: ["inapp" | shown_channel_keys()]

  defp sanitize_cadence(c), do: if(c in ChannelConfig.cadences(), do: c, else: "immediate")

  defp assign_user(socket, %{} = user) do
    prefs = Prefs.get(user)

    socket
    |> assign(:user, user)
    |> assign(:prefs, prefs)
    |> assign(:on, Map.new(Types.all_pref_keys(), fn key -> {key, enabled?(prefs, key)} end))
    |> assign_channels()
  end

  defp assign_user(socket, _), do: socket

  defp assign_channels(socket) do
    user = socket.assigns.user
    configs = ChannelConfig.all_for(user)
    channels = socket.assigns.channels

    # CONNECTED channels get a column of switches (Email is always connected);
    # one that can be connected gets a column with a Connect link and
    # disabled cells.
    {active, rest} = Enum.split_with(channels, &configured_channel?(&1, configs, user.uuid))
    connectable = for channel <- rest, path = connect_path(channel), do: {channel, path}

    socket
    |> assign(:channel_configs, configs)
    |> assign(:active_channels, active)
    |> assign(:connectable_channels, connectable)
  end

  defp configured_channel?(channel, configs, uuid) do
    config = Map.get(configs, channel.key(), %{})

    case Channels.configured_state(channel, uuid, config) do
      # The check fails (a module bug, a dead pool): a channel with a stored
      # config keeps its column, so the person can still switch off the one
      # channel that is failing — with the guarded `configured?/3` the column
      # vanished and the failing channel stayed a routing target with no off
      # switch. Routing still asks `target?/2` on every send, so the column
      # grants nothing. A channel with no stored config is left out, as before.
      :failed -> Map.has_key?(configs, channel.key())
      configured -> configured
    end
  end

  defp connect_path(channel), do: Channels.connect_path(channel)

  @doc false
  # The DOM id of a type's or sub-type's row: what a notification's "why you
  # got this" link points at (`PhoenixKit.Notifications.Render.reason/2`).
  # The key as it is: a sub-type's dot keeps it apart from a type whose
  # own key has a dash in that place.
  def row_id(key), do: "notif-" <> key

  defp enabled?(prefs, key) do
    case Map.get(prefs, key) do
      v when is_boolean(v) -> v
      _ -> Types.default_for(key)
    end
  end

  defp channel_type_on?(configs, channel_key, type),
    do: ChannelConfig.type_enabled?(Map.get(configs, channel_key, %{}), type, channel_key)

  # Whether the type itself can go out on a channel: it has no sub-types, or
  # keeps some actions of its own beside them. Otherwise its sub-types' switches
  # are the only ones.
  defp routable?(%{sub_types: subs, actions: actions}), do: subs == [] or actions != []

  # The keys a cadence is chosen for: the type itself when it is routable, and
  # its sub-types.
  defp leaves(type) do
    own = if routable?(type), do: [type], else: []
    Enum.map(own ++ type.sub_types, &%{key: &1.key, label: Types.translate(&1, :label)})
  end

  defp cadence_of(configs, channel_key, type_key),
    do: ChannelConfig.cadence(Map.get(configs, channel_key, %{}), type_key)

  # DOM id of a type's kept-in-DOM aggregate dialog (trigger + modal share it).
  defp agg_id(type_key), do: "pk-agg-" <> type_key

  @impl true
  def render(assigns) do
    ~H"""
    <PhoenixKitWeb.Components.LayoutWrapper.app_layout
      socket={@socket}
      flash={@flash}
      phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
      page_title={gettext("My Settings")}
      page_subtitle={gettext("Choose which notifications you receive, and where")}
      current_path={@url_path}
      project_title={@project_title}
      current_locale={assigns[:current_locale]}
    >
      <div class="py-4 md:p-6 max-w-3xl mx-auto space-y-4">
        <%!-- No form recovery: a reconnect would replay the page's old
             switches as a change and overwrite what was saved since. --%>
        <form
          id="notification-settings-form"
          phx-change="form_changed"
          phx-submit="save"
          phx-auto-recover="ignore"
        >
          <%!-- Column header: In-app + one per CONNECTED channel, then the
               channels that can still be connected, with the link. It stays
               in view under the admin bar (h-16) while the list scrolls: the
               switches below show no name of their own. Below `md` there is
               no room for columns: each switch shows its name instead, and
               this row dissolves (`contents`) into the save status, which
               stays in view, and a line per channel that needs attention. --%>
          <div
            id="notification-settings-columns"
            class="contents md:sticky md:top-16 md:z-20 md:flex md:items-end md:gap-3 md:px-4 md:py-2 md:mb-2 md:bg-base-100 md:border-b md:border-base-200"
          >
            <div class="max-md:sticky max-md:top-16 max-md:z-20 max-md:bg-base-100 md:flex-1 md:min-w-0">
              <p
                :if={@saved_at && not @save_failed}
                id="notification-settings-saved"
                class="text-xs text-success flex items-center gap-1 max-md:px-4 max-md:py-2"
                role="status"
              >
                <.icon name="hero-check" class="w-3.5 h-3.5" /> {gettext("Saved")}
              </p>
              <p
                :if={@save_failed}
                id="notification-settings-failed"
                class="text-xs text-error flex items-center gap-1 max-md:px-4 max-md:py-2"
                role="alert"
              >
                <.icon name="hero-exclamation-triangle" class="w-3.5 h-3.5" />
                {gettext("Could not save — the switches show what is stored.")}
              </p>
            </div>
            <div class="hidden md:block w-14"></div>
            <div class="hidden md:block w-16 text-center text-[11px] font-medium text-base-content/50 uppercase tracking-wide">
              {gettext("In-app")}
            </div>
            <div
              :for={channel <- @active_channels}
              class={[
                "md:w-16 md:text-center md:text-[11px] font-medium text-base-content/50 md:uppercase md:tracking-wide",
                "max-md:items-baseline max-md:gap-2 max-md:px-4 max-md:pb-2 max-md:text-sm",
                if(channel_paused?(@channel_configs, channel.key()),
                  do: "max-md:flex",
                  else: "max-md:hidden"
                )
              ]}
            >
              {Channels.label(channel)}
              <button
                :if={channel_paused?(@channel_configs, channel.key())}
                type="button"
                id={"reenable-channel-#{channel.key()}"}
                phx-click="reenable_channel"
                phx-value-channel={channel.key()}
                class="block md:mx-auto normal-case tracking-normal text-warning link link-hover"
                title={
                  gettext("Paused after a delivery failed for good: %{reason}",
                    reason: paused_reason(@channel_configs, channel.key())
                  )
                }
              >
                {gettext("Paused · Turn back on")}
              </button>
            </div>
            <div
              :for={{channel, path} <- @connectable_channels}
              class={[
                "md:w-16 md:text-center md:text-[11px] font-medium text-base-content/50 md:uppercase md:tracking-wide",
                "max-md:flex max-md:items-baseline max-md:gap-2 max-md:px-4 max-md:pb-2 max-md:text-sm"
              ]}
              data-connect={channel.key()}
            >
              {Channels.label(channel)}
              <.link
                navigate={path}
                class="block normal-case tracking-normal text-primary link link-hover"
              >
                {gettext("Connect")}
              </.link>
            </div>
          </div>

          <div class="space-y-4">
            <%= for type <- @types do %>
              <% master_on = @on[type.key] %>
              <div
                id={row_id(type.key)}
                class="card bg-base-100 shadow-sm border border-base-200 overflow-hidden scroll-mt-32 target:ring-2 target:ring-primary"
              >
                <div class="flex flex-wrap md:flex-nowrap items-start gap-3 px-4 py-4">
                  <.line_text item={type} email?={email_shown?(@active_channels)} />
                  <%!-- Aggregate popup trigger — opens the kept-in-DOM dialog
                         client-side (instant) the same frame as the click, with
                         the server push only syncing state behind it. --%>
                  <div class="w-14 flex justify-center">
                    <button
                      type="button"
                      phx-click={
                        JS.dispatch("pk:dialog-show", to: "##{agg_id(type.key)}")
                        |> JS.push("open_aggregate", value: %{type: type.key})
                      }
                      class="btn btn-ghost btn-xs gap-1"
                      title={gettext("Aggregation")}
                    >
                      <.icon name="hero-clock" class="w-4 h-4" />
                    </button>
                  </div>
                  <.switches>
                    <.switch_cell label={gettext("In-app")}>
                      <input type="hidden" name={"notification_prefs[#{type.key}]"} value="false" />
                      <input
                        type="checkbox"
                        name={"notification_prefs[#{type.key}]"}
                        value="true"
                        checked={master_on}
                        class="toggle toggle-primary"
                        aria-label={
                          gettext("%{line} in the inbox", line: Types.translate(type, :label))
                        }
                      />
                    </.switch_cell>
                    <%= for channel <- @active_channels do %>
                      <.switch_cell :if={routable?(type)} label={Channels.label(channel)}>
                        <.channel_cell
                          channel={channel}
                          type_key={type.key}
                          on?={channel_type_on?(@channel_configs, channel.key(), type)}
                        />
                      </.switch_cell>
                      <div :if={not routable?(type)} class="hidden md:block w-16"></div>
                    <% end %>
                    <div
                      :for={{channel, _path} <- @connectable_channels}
                      class="hidden md:flex w-16 justify-center"
                    >
                      <.unconnected_cell :if={routable?(type)} channel={channel} />
                    </div>
                  </.switches>
                </div>

                <ul
                  :if={type.sub_types != []}
                  class="border-t border-base-200 divide-y divide-base-200 m-0 p-0 bg-base-200/30"
                >
                  <%= for sub <- type.sub_types do %>
                    <li
                      id={row_id(sub.key)}
                      class="flex flex-wrap md:flex-nowrap items-start gap-3 pl-6 md:pl-8 pr-4 py-3 scroll-mt-32 target:bg-primary/10"
                    >
                      <.line_text item={sub} email?={email_shown?(@active_channels)} sub />
                      <div class="hidden md:block w-14"></div>
                      <.switches>
                        <.switch_cell
                          label={gettext("In-app")}
                          class={[
                            "transition-opacity",
                            not master_on && "opacity-50 pointer-events-none"
                          ]}
                        >
                          <%!-- The type's switch is the INBOX switch only: under it
                             switched off a sub-type's inbox toggle is not posted
                             at all (the stored value stands) and out of the tab
                             order. The channel cells stay live — external
                             channels are independent destinations and routing
                             never consults the inbox switch. --%>
                          <input
                            type="hidden"
                            name={"notification_prefs[#{sub.key}]"}
                            value="false"
                            disabled={not master_on}
                          />
                          <input
                            type="checkbox"
                            name={"notification_prefs[#{sub.key}]"}
                            value="true"
                            checked={@on[sub.key]}
                            disabled={not master_on}
                            class="toggle toggle-primary toggle-sm"
                            aria-label={
                              gettext("%{line} in the inbox", line: Types.translate(sub, :label))
                            }
                          />
                        </.switch_cell>
                        <.switch_cell
                          :for={channel <- @active_channels}
                          label={Channels.label(channel)}
                        >
                          <.channel_cell
                            channel={channel}
                            type_key={sub.key}
                            on?={channel_type_on?(@channel_configs, channel.key(), sub)}
                            small
                          />
                        </.switch_cell>
                        <div
                          :for={{channel, _path} <- @connectable_channels}
                          class="hidden md:flex w-16 justify-center"
                        >
                          <.unconnected_cell channel={channel} small />
                        </div>
                      </.switches>
                    </li>
                  <% end %>
                </ul>
              </div>
            <% end %>
          </div>
        </form>
      </div>

      <%!-- Aggregate dialogs — one per type, kept in the DOM so the trigger can
           open them instantly client-side (no round-trip to render). --%>
      <.modal
        :for={type <- @types}
        id={agg_id(type.key)}
        show={@modal == {:aggregate, type.key}}
        on_close="close_modal"
        keep_in_dom
        max_width="lg"
      >
        <:title>{gettext("Aggregation")} — {Types.translate(type, :label)}</:title>
        <.aggregate_body type={type} channels={@active_channels} configs={@channel_configs} />
      </.modal>
    </PhoenixKitWeb.Components.LayoutWrapper.app_layout>
    """
  end

  slot :inner_block, required: true

  # A line's switches: columns of the row from `md`, and below it a row of
  # their own under the text.
  defp switches(assigns) do
    ~H"""
    <div class="basis-full grid grid-cols-4 gap-2 md:contents" data-switches>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  # One switch under its column. The name is drawn below `md`, where there are
  # no columns, and kept for screen readers above it. A `<label>`, so on a phone
  # the name can be tapped as well.
  defp switch_cell(assigns) do
    ~H"""
    <label class={["flex flex-col items-center gap-1 md:w-16", @class]}>
      {render_slot(@inner_block)}
      <span class="text-[11px] leading-tight text-center text-base-content/60 md:sr-only">
        {@label}
      </span>
    </label>
    """
  end

  defp email_shown?(channels), do: Enum.any?(channels, &(&1.key() == "email"))

  attr :item, :map, required: true
  attr :sub, :boolean, default: false
  attr :email?, :boolean, default: false

  # A line's name, what it covers and, when declared, one example of it.
  defp line_text(assigns) do
    ~H"""
    <div class="flex-1 min-w-0">
      <p class={if(@sub, do: "text-sm", else: "font-medium text-sm")}>
        {Types.translate(@item, :label)}
      </p>
      <p :if={@item.description not in [nil, ""]} class="text-xs text-base-content/60 mt-0.5">
        {Types.translate(@item, :description)}
      </p>
      <p
        :if={Map.get(@item, :example) not in [nil, ""]}
        class="text-xs text-base-content/50 mt-0.5 italic"
        data-example
      >
        {gettext("For example: %{example}", example: Types.translate(@item, :example))}
      </p>
      <p
        :if={@email? and Map.get(@item, :email_note) not in [nil, ""]}
        class="text-xs text-base-content/60 mt-0.5"
        data-email-note
      >
        {Types.translate(@item, :email_note)}
      </p>
    </div>
    """
  end

  attr :channel, :any, required: true
  attr :small, :boolean, default: false

  # A channel not connected yet: a switch that cannot be flipped, with why.
  defp unconnected_cell(assigns) do
    ~H"""
    <input
      type="checkbox"
      disabled
      class={["toggle", @small && "toggle-sm"]}
      title={gettext("Connect %{channel} first", channel: Channels.label(@channel))}
      aria-label={gettext("Connect %{channel} first", channel: Channels.label(@channel))}
    />
    """
  end

  # A single channel routing toggle. Only rendered for CONNECTED channels
  # (unconnected ones have no column), so it's always an active toggle.
  # Styled exactly like the In-app toggle beside it (same colour, same size
  # per row): a channel column in `toggle-accent` read as a different kind of
  # switch.
  attr :channel, :any, required: true
  attr :type_key, :string, required: true
  attr :on?, :boolean, required: true
  attr :small, :boolean, default: false

  attr :disabled, :boolean,
    default: false,
    doc:
      "under a master that is off: not posted (with its hidden \"false\"), the stored value stands"

  defp channel_cell(assigns) do
    ~H"""
    <input
      type="hidden"
      name={"notification_channel[#{@channel.key()}][types][#{@type_key}]"}
      value="false"
      disabled={@disabled}
    />
    <input
      type="checkbox"
      name={"notification_channel[#{@channel.key()}][types][#{@type_key}]"}
      value="true"
      checked={@on?}
      disabled={@disabled}
      class={["toggle toggle-primary", @small && "toggle-sm"]}
    />
    """
  end

  # ── Aggregate body (rendered inside a core `<.modal keep_in_dom>`) ───────

  attr :type, :any, required: true
  attr :channels, :list, required: true
  attr :configs, :map, required: true

  defp aggregate_body(assigns) do
    # Each delivery mode gets an independent cadence: In-app (the inbox) first,
    # then each connected push channel. In-app on a digest cadence collapses to
    # one "N this hour" inbox row instead of a row per event.
    assigns =
      assign(
        assigns,
        :modes,
        [
          {"inapp", gettext("In-app")}
          | Enum.map(assigns.channels, &{&1.key(), Channels.label(&1)})
        ]
      )

    ~H"""
    <p class="text-xs text-base-content/60 mb-4">
      {gettext("Batch high-volume types into periodic summaries — set a cadence per delivery mode.")}
    </p>

    <form id={"#{agg_id(@type.key)}-form"} phx-submit="save_cadences" class="space-y-4">
      <div :for={leaf <- leaves(@type)} class="border-b border-base-200 pb-3 last:border-0">
        <p class="text-sm font-medium mb-2">{leaf.label}</p>
        <div class="grid grid-cols-2 gap-3">
          <.select
            :for={{mode_key, mode_label} <- @modes}
            name={"cadence[#{mode_key}][#{leaf.key}]"}
            label={mode_label}
            value={cadence_of(@configs, mode_key, leaf.key)}
            options={Enum.map(ChannelConfig.cadences(), &{cadence_label(&1), &1})}
            class="select-sm"
          />
        </div>
      </div>

      <div class="flex justify-end gap-2 pt-1">
        <button type="button" phx-click="close_modal" class="btn btn-ghost btn-sm">
          {gettext("Cancel")}
        </button>
        <button type="submit" class="btn btn-primary btn-sm">{gettext("Save")}</button>
      </div>
    </form>
    """
  end

  defp cadence_label("immediate"), do: gettext("Immediate")
  defp cadence_label("hourly"), do: gettext("Hourly")
  defp cadence_label("12h"), do: gettext("Every 12 hours")
  defp cadence_label("daily"), do: gettext("Daily")
  defp cadence_label("weekly"), do: gettext("Weekly")
  defp cadence_label(other), do: other
end
