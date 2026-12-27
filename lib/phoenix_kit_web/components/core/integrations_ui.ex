defmodule PhoenixKitWeb.Components.Core.IntegrationsUI do
  @moduledoc """
  Shared UI for the integration setup screens — the provider picker, the
  provider/status header card, a single setup field, and the collapsible
  setup instructions, plus the small display helpers they need
  (status badge, relative timestamps, inline markdown).

  Extracted so the website-wide integrations pages
  (`Live.Settings.Integrations` / `IntegrationForm`) and the personal
  pages (`Live.Integrations.MyIntegrations` / `MyIntegrationForm`) render
  the *same* markup instead of drifting apart. The personal screens use it
  today; the website screens carry their own equivalents pending a
  convergence pass.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.AWS.IamPolicy
  alias PhoenixKit.AWS.InfrastructureSetup
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKitWeb.Components.Core.SESProvision

  # ── Display helpers ──────────────────────────────────────────────────

  @doc "Maps a connection status string to `{daisyUI badge class, label}`."
  @spec integration_status_badge(String.t() | nil) :: {String.t(), String.t()}
  def integration_status_badge("connected"), do: {"badge-success", gettext("Connected")}
  def integration_status_badge("configured"), do: {"badge-warning", gettext("Not tested")}
  def integration_status_badge("disconnected"), do: {"badge-ghost", gettext("Not connected")}
  def integration_status_badge("error"), do: {"badge-error", gettext("Error")}
  def integration_status_badge(_), do: {"badge-ghost", gettext("Not configured")}

  @doc """
  How a stored check note should read, as `{text class, icon}`.

  An error is an error. A connection nothing has tested yet is a caution. But
  a note on a *connected* connection is a standing fact about it — the account
  it belongs to, the bot it is, a permission it lacks — and a fact is
  information, not a warning: a green connection with an orange triangle
  beside it reads as a problem that isn't there. Readings that go stale are not
  stored at all (`t:PhoenixKit.Integrations.Probe.note/0`).
  """
  @spec validation_note_style(String.t() | nil) :: {String.t(), String.t()}
  def validation_note_style("error"), do: {"text-error", "hero-exclamation-triangle"}

  def validation_note_style("connected"),
    do: {"text-base-content/70", "hero-information-circle"}

  def validation_note_style(_status), do: {"text-warning", "hero-exclamation-triangle"}

  @doc """
  Humanizes a UTC ISO8601 timestamp into a relative phrase like
  "2 hours ago" / "3 days ago" / "Apr 28 2026". `nil`/`""` → `nil`; falls
  back to the raw string on parse failure.
  """
  @spec format_relative(String.t() | nil) :: String.t() | nil
  def format_relative(nil), do: nil
  def format_relative(""), do: nil

  def format_relative(iso_string) when is_binary(iso_string) do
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

  # The link example is in backticks on purpose. Unfenced, ExDoc reads
  # `[links](url)` as a real markdown link and publishes `<a href="url">`, which
  # 404s from the hexdocs page — the same class of dead link #700 set out to
  # remove, and the two "references file \"url\"" warnings it left behind.
  # Backticked, it renders as the syntax this function accepts, which is what the
  # sentence is describing anyway.
  @doc "Simple inline markdown: `**bold**`, `[links](url)`, `` `code` `` and `{variables}`."
  @spec render_markdown_inline(String.t(), map() | keyword()) :: String.t()
  def render_markdown_inline(text, vars) do
    text
    |> replace_vars(vars)
    |> String.replace(~r/`(.+?)`/, "<code class=\"bg-base-300 px-1 rounded text-xs\">\\1</code>")
    |> String.replace(~r/\*\*(.+?)\*\*/, "<strong>\\1</strong>")
    |> String.replace(
      ~r/\[(.+?)\]\((.+?)\)/,
      "<a href=\"\\2\" target=\"_blank\" rel=\"noopener noreferrer\">\\1</a>"
    )
  end

  defp replace_vars(text, vars) do
    Enum.reduce(vars, text, fn {key, value}, acc ->
      # `to_string/1` guards against a non-binary value reaching
      # `safe_to_string/1`, which would crash.
      escaped =
        (value || "")
        |> to_string()
        |> Phoenix.HTML.html_escape()
        |> Phoenix.HTML.safe_to_string()

      String.replace(acc, "{#{key}}", escaped)
    end)
  end

  # ── Components ───────────────────────────────────────────────────────

  @doc "Summarizes storage dependencies without exposing credentials."
  def usage_summary(uses) do
    Enum.map_join(uses, "; ", fn use ->
      library = if use.private_library, do: gettext("User library (private)"), else: use.library
      label = library || gettext("Unassigned bucket")

      role =
        case use.role do
          "primary" -> gettext("Primary")
          "backup" -> gettext("Backup")
          "replica" -> gettext("Replica")
          _ -> gettext("Storage")
        end

      "#{label} · #{use.bucket || use.bucket_label} · #{role}" <>
        if(use.trashed, do: " · " <> gettext("In trash"), else: "") <>
        if(use.enabled, do: "", else: " · " <> gettext("Disabled"))
    end)
  end

  attr :usage, :list, required: true

  def connection_usage(assigns) do
    ~H"""
    <div :if={@usage != []} class="text-sm space-y-1" data-integration-usage>
      <p class="font-medium">{gettext("Used by")}</p>
      <ul>
        <li :for={use <- @usage}>{usage_summary([use])}</li>
      </ul>
      <p class="text-base-content/60">
        {gettext(
          "Storage depends on this connection. Removal and disconnection are blocked. To rotate keys, the new credentials must pass a test on every bucket."
        )}
      </p>
    </div>
    """
  end

  def integration_error({:in_use, _}),
    do: gettext("Storage depends on this connection. It cannot be removed or disconnected.")

  def integration_error(:storage_changed),
    do:
      gettext(
        "The connection or its storage usage changed during testing. Refresh and try again."
      )

  def integration_error(:invalid_cdn_source),
    do:
      gettext(
        "Choose an enabled bucket without another CDN mapping and enter its HTTPS origin URL."
      )

  def integration_error(:empty_name), do: gettext("Please enter a connection name.")

  def integration_error(:service_immutable),
    do: gettext("The service cannot be changed. Create a new integration for another service.")

  def integration_error(:storage_destination_immutable),
    do:
      gettext(
        "This connection is used by storage. Create another integration to change its destination."
      )

  def integration_error(:storage_credentials_required),
    do: gettext("Storage in use requires both an access key and a secret key.")

  def integration_error({:storage_validation_failed, name}),
    do:
      gettext(
        "New credentials could not access bucket %{bucket}. The saved credentials were kept.",
        bucket: name
      )

  def integration_error(_),
    do: gettext("The integration could not be updated. Refresh and try again.")

  @doc false
  def picker_state(offered, params, owner, path) do
    context =
      case Ecto.UUID.cast(params["source_bucket_uuid"]) do
        {:ok, id} -> %{"source_bucket_uuid" => id, "service" => "cdn_delivery"}
        _ -> if is_binary(params["service"]), do: Map.take(params, ["service"]), else: %{}
      end

    services =
      offered
      |> Enum.flat_map(&(&1[:capabilities] || []))
      |> Enum.map(&to_string/1)
      |> Enum.uniq()
      |> Enum.sort()

    service = context["service"]

    providers =
      if service in [nil, ""],
        do: offered,
        else:
          Enum.filter(offered, fn p ->
            Enum.any?(p[:capabilities] || [], &(to_string(&1) == service))
          end)

    existing =
      if context["source_bucket_uuid"] && is_nil(params["provider"]) do
        for {id, name} <-
              PhoenixKit.Integrations.unmapped_cdn_connections(
                Enum.map(providers, & &1.key),
                owner
              ) do
          {name,
           picker_path(
             Path.join(Path.dirname(path), id),
             Map.take(context, ["source_bucket_uuid"]),
             %{}
           )}
        end
      else
        []
      end

    %{context: context, services: services, providers: providers, existing: existing}
  end

  def source_prefill(data, params) do
    if data["source_bucket_uuid"] in [nil, ""],
      do: Map.take(params, ["source_bucket_uuid"]),
      else: %{}
  end

  def picker_path(path, context, extra) do
    query =
      context
      |> Map.merge(extra)
      |> Map.reject(fn {_, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    if query == "", do: path, else: path <> "?" <> query
  end

  defp service_name("cdn_delivery"), do: gettext("CDN")
  defp service_name("object_storage"), do: gettext("Object Storage")
  defp service_name(service), do: Phoenix.Naming.humanize(service)

  @doc """
  Provider picker — a card grid, one card per provider. Clicking a card
  pushes `event` (default `"select_provider"`) with `phx-value-provider`.
  """
  attr :providers, :list, required: true
  attr :event, :string, default: "select_provider"
  attr :picker, :map, required: true

  def provider_picker(assigns) do
    ~H"""
    <form
      :if={!@picker.context["source_bucket_uuid"]}
      id="integration-service-filter"
      phx-change="filter_service"
      class="fieldset mb-4"
    >
      <label>
        {gettext("Service")}
        <select name="service" class="select">
          <option value="">{gettext("All services")}</option>
          <option
            :for={key <- @picker.services}
            value={key}
            selected={@picker.context["service"] == key}
          >
            {service_name(key)}
          </option>
        </select>
      </label>
    </form>
    <h2 :if={@picker.context["source_bucket_uuid"]} class="text-lg font-semibold mb-4">
      {gettext("Choose a CDN provider")}
    </h2>
    <div :if={@picker.existing != []} class="mb-4">
      <h3 class="font-medium">{gettext("Use an existing connection")}</h3>
      <.link :for={{name, path} <- @picker.existing} navigate={path} class="link block">{name}</.link>
    </div>
    <p :if={@providers == []}>{gettext("No providers are available for this service.")}</p>
    <div class="grid grid-cols-1 sm:grid-cols-2 gap-3">
      <button
        :for={provider <- @providers}
        phx-click={@event}
        phx-value-provider={provider.key}
        class="card bg-base-100 shadow-sm border border-base-300 hover:border-primary transition-colors cursor-pointer"
      >
        <div class="card-body p-4 flex-row items-center gap-3">
          <span class="w-10 h-10 flex items-center justify-center bg-base-200 rounded-lg shrink-0">
            <.icon name={provider.icon} class="w-5 h-5" />
          </span>
          <div class="text-left min-w-0">
            <div class="font-semibold">{provider.name}</div>
            <div class="text-xs text-base-content/60">{provider.description}</div>
          </div>
        </div>
      </button>
    </div>
    """
  end

  @doc """
  Provider info / status header card. No badge is shown until the
  connection has actually been saved (`name` set) — a fresh `/new` flow has
  nothing to report yet.
  """
  attr :provider, :map, required: true
  attr :data, :map, required: true
  attr :name, :string, default: nil

  def provider_status_card(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow-sm">
      <div class="card-body py-4">
        <div class="flex items-center gap-3">
          <span class="w-10 h-10 flex items-center justify-center bg-base-200 rounded-lg shrink-0">
            <.icon name={@provider.icon} class="w-5 h-5" />
          </span>
          <div class="flex-1 min-w-0">
            <div class="flex items-center gap-2 flex-wrap">
              <h2 class="text-lg font-semibold">{@provider.name}</h2>
              <%= cond do %>
                <% @name == nil -> %>
                <% @data["status"] == "connected" -> %>
                  <span class="badge badge-success badge-sm gap-1">
                    <.icon name="hero-check-circle" class="w-3 h-3" />
                    {gettext("Connected")}
                  </span>
                <% @data["status"] == "configured" -> %>
                  <span class="badge badge-warning badge-sm">{gettext("Not tested")}</span>
                <% @data["status"] == "error" -> %>
                  <span class="badge badge-error badge-sm">{gettext("Error")}</span>
                <% true -> %>
                  <span class="badge badge-ghost badge-sm">{gettext("Not connected")}</span>
              <% end %>
              <span :if={@data["external_account_id"]} class="text-sm text-base-content/60 truncate">
                · {@data["external_account_id"]}
              </span>
            </div>

            <div
              :if={
                @name != nil &&
                  (@data["validation_status"] || @data["last_validated_at"] ||
                     @data["connected_at"])
              }
              class="mt-1.5 flex flex-wrap gap-x-3 gap-y-1 text-xs items-center"
            >
              <% {note_class, note_icon} = validation_note_style(@data["status"]) %>
              <span
                :if={@data["validation_status"] not in [nil, "", "ok"]}
                class={["inline-flex items-center gap-1", note_class]}
              >
                <.icon name={note_icon} class="w-3 h-3" />
                {@data["validation_status"]}
              </span>
              <span
                :if={format_relative(@data["last_validated_at"])}
                class="text-base-content/50 inline-flex items-center gap-1"
              >
                <.icon name="hero-signal" class="w-3 h-3" />
                {gettext("Last tested")} {format_relative(@data["last_validated_at"])}
              </span>
              <span
                :if={
                  format_relative(@data["connected_at"]) &&
                    @data["connected_at"] != @data["last_validated_at"]
                }
                class="text-base-content/50 inline-flex items-center gap-1"
              >
                <.icon name="hero-link" class="w-3 h-3" />
                {gettext("Connected")} {format_relative(@data["connected_at"])}
              </span>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  A single provider setup field, rendered from the field's `:type`.

  Credential-shaped fields stay `type="text"` on purpose — they're API keys /
  tokens, not site logins, and `type="password"` would trigger browsers'
  password-save heuristics. `:select`, `:textarea` and `:number` render as
  themselves; anything else falls back to a text input, so a provider that
  declares a type this component has never heard of still gets a usable field
  rather than a blank spot in the form.

  A `:select` with no stored value falls to the first option, so a provider
  should list its default first (that is how the SMTP `security` / `auth` /
  `verify_cert` fields keep their historical behavior on connections created
  before they existed).

  `:password` fields never echo a saved secret back into the markup (D011 —
  it used to round-trip in plain text on every `Edit` render). Resolution is
  three-way, in priority order:

    1. `typed_value` present — the operator just typed this (a dry-run Test
       re-render, `/new` flow) — show it verbatim, unmasked.
    2. No typed value, `saved_value` present, and the field is `:password` —
       show an empty input with the same "already configured" placeholder
       `Authorization` uses for its OAuth secrets (S009, `oauth_secret_placeholder/2`
       in `authorization.ex`) — same class of leak, same wording, so an
       operator doesn't see two phrasings of "a secret is already saved" in
       the same admin. An empty submit for an untouched password field is
       already read as "keep the existing credential" on the save side
       (`extract_setup_attrs/2` and its mirror in `MyIntegrationForm`), so
       this empty render is exactly what that save path expects.
    3. Otherwise — plain fields, or a `:password` field with nothing saved
       yet — show `saved_value` as before.
  """
  attr :field, :map, required: true
  attr :typed_value, :string, default: nil
  attr :saved_value, :string, default: ""

  def setup_field(assigns) do
    assigns =
      assigns
      |> assign(:value, setup_field_value(assigns))
      |> assign(:placeholder, setup_field_placeholder(assigns))
      |> assign(:required, setup_field_required?(assigns))

    ~H"""
    <div class="fieldset">
      <label class="label" for={"field-#{@field.key}"}>
        <span class="fieldset-legend">
          {@field.label}
          <span :if={@field.required} class="text-error">*</span>
        </span>
      </label>

      <%!-- Soft accesses on purpose: providers may be contributed by external
           modules through `integration_providers/0`, and a field map missing
           :type / :options / :placeholder must fall back to a text input, not
           take the whole form down with a KeyError. --%>
      <%!-- `on_change` (a field's own `phx-change`) is how a field re-shapes
           the form — the object-storage service choice — without every other
           input pushing an event per keystroke. `prompt` is a leading empty
           option, so a required choice starts unmade instead of on the first
           entry; `groups` renders `<optgroup>`s. --%>
      <select
        :if={field_type(@field) == :select}
        name={@field.key}
        id={"field-#{@field.key}"}
        class="select w-full"
        required={@field.required}
        phx-change={Map.get(@field, :on_change)}
      >
        <option :if={Map.get(@field, :prompt)} value="" selected={@value == ""}>
          {@field.prompt}
        </option>
        <option
          :for={option <- Map.get(@field, :options) || []}
          value={option.value}
          selected={option.value == @value}
        >
          {option.label}
        </option>
        <optgroup :for={{label, options} <- Map.get(@field, :groups) || []} label={label}>
          <option :for={option <- options} value={option.value} selected={option.value == @value}>
            {option.label}
          </option>
        </optgroup>
      </select>

      <%!-- Free text with suggestions, for a list that may be out of date. --%>
      <input
        :if={field_type(@field) == :combo}
        type="text"
        name={@field.key}
        id={"field-#{@field.key}"}
        value={@value}
        list={"field-#{@field.key}-options"}
        class="input w-full"
        placeholder={@placeholder}
        required={@required}
        autocomplete="off"
        spellcheck="false"
      />
      <datalist :if={field_type(@field) == :combo} id={"field-#{@field.key}-options"}>
        <option :for={option <- Map.get(@field, :options) || []} value={option.value}>
          {option.label}
        </option>
      </datalist>

      <textarea
        :if={field_type(@field) == :textarea}
        name={@field.key}
        id={"field-#{@field.key}"}
        class="textarea w-full font-mono text-xs"
        rows="5"
        placeholder={@placeholder}
        required={@field.required}
        autocomplete="off"
      >{@value}</textarea>

      <input
        :if={field_type(@field) not in [:select, :textarea, :combo]}
        type={if field_type(@field) == :number, do: "number", else: "text"}
        name={@field.key}
        id={"field-#{@field.key}"}
        value={@value}
        class="input w-full"
        placeholder={@placeholder}
        required={@required}
        autocomplete="off"
      />

      <label :if={Map.get(@field, :help)} class="label">
        <span class="fieldset-label text-base-content/50">{@field.help}</span>
      </label>
    </div>
    """
  end

  defp field_type(field), do: Map.get(field, :type) || :text

  defp setup_field_value(%{typed_value: typed, saved_value: saved, field: field}) do
    cond do
      field_type(field) == :password and typed in [nil, ""] and saved != "" -> ""
      not is_nil(typed) -> typed
      true -> saved
    end
  end

  # A masked secret renders empty, and empty means "keep the saved one" — so it
  # cannot also be `required`, or the browser refuses Save Changes until the
  # secret is typed again (e.g. when only a login next to it changed).
  defp setup_field_required?(%{typed_value: typed, saved_value: saved, field: field}) do
    # `== true`: a provider may leave `required` nil, which every other reader
    # takes as false.
    field.required == true and
      not (typed in [nil, ""] and field_type(field) == :password and saved != "")
  end

  defp setup_field_placeholder(%{typed_value: typed, saved_value: saved, field: field}) do
    if typed in [nil, ""] and field_type(field) == :password and saved != "" do
      # Same string as `Authorization`'s `oauth_secret_placeholder/2` (S009) —
      # not a call to it, since this core component shouldn't depend on a
      # LiveView module. The shared string is what matters: one wording for
      # "a secret is already saved", not two.
      gettext("A secret is already configured — leave blank to keep the current value")
    else
      Map.get(field, :placeholder) || ""
    end
  end

  @doc """
  Collapsible provider setup instructions (from the provider definition).
  `open` defaults closed; callers pass `open={@name == nil}` to keep it open
  during first-time setup. `scope` picks the sections meant for that surface
  (`Providers.instructions_for/2`).

  A section with `:ways` shows them as tabs, the first open (see
  `Providers.instructions_for/2`). A way's `:component` is rendered here by key:
  `:cloudshell_script` is the CloudShell script of Amazon SES (`script`, with
  `user_name` in its input and `swap` below it) and `:admin_provision` the form of
  the temporary admin key (`provision`, see `SESProvision`); any other key renders
  nothing.

  Links may use `{console_host}` and `{region_query}`: the console of `region`
  and its query string when `region` is a valid AWS region, the global console
  and nothing otherwise.
  """
  attr :id, :string, default: nil
  attr :provider, :map, required: true
  attr :scope, :atom, default: :personal, values: [:system, :personal]
  attr :redirect_uri, :string, default: nil
  attr :open, :boolean, default: false

  attr :region, :string,
    default: nil,
    doc: "the connection's AWS region, for sections with policies and links"

  attr :script, :string,
    default: nil,
    doc:
      "the CloudShell script; `nil` is the \"no region yet\" state and shows \"Choose the region first\" in its place, so every caller that renders an Amazon SES panel passes it (`SESSetupScriptState.instructions_attrs/6`)"

  attr :swap, :string,
    default: nil,
    doc: "the one-line command that swaps the setup policy for the running one, or `nil`"

  attr :user_name, :string, default: "", doc: "what the script's IAM user name input shows"

  attr :user_name_default, :string,
    default: nil,
    doc:
      "the proposed IAM user name: the input's placeholder, and what is used when it is emptied"

  attr :user_name_fallback, :string,
    default: nil,
    doc: "the name the script uses because the typed one is not allowed, or `nil`"

  attr :names, :map,
    default: nil,
    doc:
      "the resource names the policies are built with (`IamPolicy.names_from_tracking/1` or `InfrastructureSetup.resource_names/1`); `nil` derives them from the project title on every render"

  attr :provision, :any,
    default: nil,
    doc:
      "the state of the temporary admin key form (`SESProvisionState.view/4`), `nil` where the form does not exist"

  def setup_instructions(assigns) do
    assigns =
      assigns
      |> assign(:sections, Providers.instructions_for(assigns.provider, assigns.scope))
      |> assign(:vars, link_vars(assigns.redirect_uri, assigns.region))
      |> assign(:prefix, assigns.id || "setup-instructions")

    ~H"""
    <details
      :if={@sections != []}
      id={@id}
      class="card bg-base-200/50"
      open={@open}
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
    >
      <summary class="card-body cursor-pointer flex-row items-center gap-2 select-none">
        <.icon name="hero-book-open" class="w-4 h-4" />
        <h3 class="font-semibold text-base-content text-base">
          {gettext("Setup Instructions")}
        </h3>
        <.icon name="hero-chevron-down" class="w-4 h-4 ml-auto text-base-content/40" />
      </summary>
      <div class="card-body pt-0 text-sm text-base-content/70 space-y-4">
        <div :for={{section, idx} <- Enum.with_index(@sections)}>
          <h4 class="font-semibold text-base-content">
            {idx + 1}. {section.title}
          </h4>
          <.instruction_note :if={Map.get(section, :note)} note={section.note} vars={@vars} />
          <.instruction_steps :if={Map.get(section, :steps)} steps={section.steps} vars={@vars} />
          <.aws_ses_policies
            :if={Map.get(section, :policies)}
            policies={section.policies}
            region={@region}
            names={@names}
            choose_region
          />
          <.instruction_ways
            :if={Map.get(section, :ways)}
            ways={section.ways}
            prefix={"#{@prefix}-#{idx}"}
            vars={@vars}
            region={@region}
            names={@names}
            scope={@scope}
            script={@script}
            swap={@swap}
            user_name={@user_name}
            user_name_default={@user_name_default}
            user_name_fallback={@user_name_fallback}
            provision={@provision}
          />
        </div>
      </div>
    </details>
    """
  end

  # `{console_host}` and `{region_query}` only ever carry a valid region: the
  # value goes into a hostname.
  defp link_vars(redirect_uri, region) do
    %{
      "redirect_uri" => redirect_uri || "",
      "console_host" => Region.console_host(region),
      "region_query" => Region.region_query(region)
    }
  end

  attr :note, :string, required: true
  attr :vars, :map, required: true

  defp instruction_note(assigns) do
    ~H"""
    <p class="text-xs text-base-content/50 mt-1 ml-2 mb-2">
      <span class="[&>a]:link [&>strong]:font-semibold [&>strong]:text-base-content/70">
        {Phoenix.HTML.raw(render_markdown_inline(@note, @vars))}
      </span>
    </p>
    """
  end

  attr :steps, :list, required: true
  attr :vars, :map, required: true

  defp instruction_steps(assigns) do
    ~H"""
    <ol class="list-decimal list-inside space-y-1 mt-1 ml-2">
      <li :for={{text, _detail} <- @steps}>
        <span class="[&>a]:link [&>a]:link-primary [&>strong]:font-semibold [&>strong]:text-base-content">
          {Phoenix.HTML.raw(render_markdown_inline(text, @vars))}
        </span>
      </li>
    </ol>
    """
  end

  # The ways of a section as daisyUI tabs. The radio inputs are
  # `phx-update="ignore"`: LiveView would otherwise put the checked tab back to
  # the first one on every re-render (a region change, a user name edit), and the
  # reader's choice with it.
  attr :ways, :list, required: true
  attr :prefix, :string, required: true
  attr :vars, :map, required: true
  attr :region, :string, default: nil
  attr :names, :map, default: nil
  attr :scope, :atom, required: true
  attr :script, :string, default: nil
  attr :swap, :string, default: nil
  attr :user_name, :string, default: ""
  attr :user_name_default, :string, default: nil
  attr :user_name_fallback, :string, default: nil
  attr :provision, :any, default: nil

  defp instruction_ways(assigns) do
    ~H"""
    <div role="tablist" class="tabs tabs-lift mt-2 ml-2">
      <%= for {way, position} <- Enum.with_index(@ways) do %>
        <input
          type="radio"
          id={"#{@prefix}-way-#{way.key}"}
          name={"#{@prefix}-ways"}
          class="tab"
          aria-label={way.title}
          checked={position == 0}
          phx-update="ignore"
        />
        <div
          role="tabpanel"
          aria-labelledby={"#{@prefix}-way-#{way.key}"}
          id={"#{@prefix}-way-#{way.key}-panel"}
          class="tab-content bg-base-100 border-base-300 rounded-box p-4 space-y-3"
        >
          <.instruction_steps :if={Map.get(way, :steps)} steps={way.steps} vars={@vars} />
          <.way_component
            :if={Map.get(way, :component)}
            component={way.component}
            scope={@scope}
            region={@region}
            script={@script}
            swap={@swap}
            user_name={@user_name}
            user_name_default={@user_name_default}
            user_name_fallback={@user_name_fallback}
            provision={@provision}
          />
          <.aws_ses_policies
            :if={Map.get(way, :policies)}
            policies={way.policies}
            region={@region}
            names={@names}
            choose_region
          />
          <.instruction_note :if={Map.get(way, :note)} note={way.note} vars={@vars} />
        </div>
      <% end %>
    </div>
    """
  end

  attr :component, :atom, required: true
  attr :scope, :atom, required: true
  attr :region, :string, default: nil
  attr :script, :string, default: nil
  attr :swap, :string, default: nil
  attr :user_name, :string, default: ""
  attr :user_name_default, :string, default: nil
  attr :user_name_fallback, :string, default: nil
  attr :provision, :any, default: nil

  defp way_component(%{component: :cloudshell_script} = assigns) do
    ~H"""
    <.cloudshell_script
      script={@script}
      swap={@swap}
      user_name={@user_name}
      user_name_default={@user_name_default}
      user_name_fallback={@user_name_fallback}
    />
    """
  end

  # The form of the temporary admin key exists on the system form only: without
  # its state (`provision`) there is nothing to render.
  defp way_component(%{component: :admin_provision, provision: %{}} = assigns) do
    ~H"""
    <SESProvision.admin_provision
      provision={@provision}
      region={@region}
      user_name={@user_name}
      user_name_default={@user_name_default}
    />
    <%!-- The key this tab saved holds the setup policy, as the script's does: the
         same command narrows it, shown once a run has finished. --%>
    <.swap_command
      :if={@swap && match?({:done, _}, @provision.outcome)}
      id="aws-ses-provision-swap"
      swap={@swap}
    />
    """
  end

  # The extension point of the ways that need more than text.
  defp way_component(assigns) do
    ~H"""
    """
  end

  attr :script, :string, default: nil
  attr :swap, :string, default: nil
  attr :user_name, :string, default: ""
  attr :user_name_default, :string, default: nil
  attr :user_name_fallback, :string, default: nil

  defp cloudshell_script(assigns) do
    ~H"""
    <div id="aws-ses-cloudshell" class="space-y-3">
      <form id="aws-ses-user-name-form" phx-change="ses_user_name_changed" data-pk-no-submit>
        <label class="flex flex-col gap-1 w-full max-w-md">
          <span class="text-xs font-medium text-base-content">
            {gettext("IAM user name")}
          </span>
          <input
            type="text"
            id="aws-ses-user-name"
            name="user_name"
            value={@user_name}
            placeholder={@user_name_default}
            maxlength="64"
            autocomplete="off"
            spellcheck="false"
            phx-debounce="300"
            class="input input-sm w-full font-mono"
          />
        </label>
        <p
          :if={@user_name_fallback}
          id="aws-ses-user-name-fallback"
          class="text-xs text-warning mt-1"
        >
          {gettext("That name is not allowed here: the script uses %{name}.",
            name: @user_name_fallback
          )}
        </p>
        <p
          :if={@user_name_default && String.trim(@user_name) == ""}
          id="aws-ses-user-name-using"
          class="text-xs text-base-content/60 mt-1"
        >
          {gettext("Using %{name}", name: @user_name_default)}
        </p>
        <p :if={!@user_name_fallback} class="text-xs text-base-content/50 mt-1">
          {gettext(
            "Letters, digits and + = , . @ _ - only, up to 64 characters, starting with a letter or digit."
          )}
        </p>
      </form>

      <p :if={@script == nil} id="aws-ses-cloudshell-no-region" class="text-sm text-warning">
        {gettext("Choose the region first")}
      </p>

      <.copy_block :if={@script} id="aws-ses-cloudshell-script" text={@script} />

      <ul :if={@script} class="list-disc list-inside text-xs text-base-content/60 space-y-1">
        <li>
          {gettext(
            "Running the script again is safe: it reuses the user it made and makes a new access key. The earlier key stays active until you delete it in the IAM console."
          )}
        </li>
        <li>
          {gettext("If you used another IAM user name before, type it above before running again.")}
        </li>
        <li>
          {gettext(
            "If AWS says the user does not exist right after creating it, run the script again."
          )}
        </li>
        <li :if={@swap}>
          {gettext("Running it again also puts the setup policy back over a narrowed running policy.")}
        </li>
      </ul>

      <.swap_command :if={@script && @swap} id="aws-ses-cloudshell-swap" swap={@swap} />
    </div>
    """
  end

  # The command that narrows a key from the setup policy to the running one. The
  # script's tab and the temporary admin key's tab both leave such a key behind.
  attr :id, :string, required: true
  attr :swap, :string, required: true

  defp swap_command(assigns) do
    ~H"""
    <div id={@id} class="space-y-2">
      <p class="text-xs text-base-content/60">
        {gettext(
          "After Setup Infrastructure has succeeded (Settings → Emails Transactional), run this in CloudShell to replace the setup policy with the running policy:"
        )}
      </p>
      <.copy_block id={"#{@id}-command"} text={@swap} />
      <p id={"#{@id}-note"} class="text-xs text-base-content/60">
        {gettext(
          "This replaces the inline policy phoenixkit-ses-setup. If you added the setup policy by hand under another name, delete that one in the IAM console."
        )}
        {gettext(
          "The queue names in the policy come from the project title as it is now: it assumes the title has not changed since Setup Infrastructure."
        )}
      </p>
    </div>
    """
  end

  @doc "A block of text with a Copy button; the copy is made in the browser (`data-pk-copy-from`)."
  attr :id, :string, required: true
  attr :text, :string, required: true

  def copy_block(assigns) do
    ~H"""
    <div class="relative">
      <pre
        id={@id}
        class="text-xs font-mono bg-base-200 text-base-content rounded p-3 pr-20 overflow-x-auto max-h-96"
      >{@text}</pre>
      <button
        type="button"
        class="btn btn-xs btn-outline absolute top-2 right-2"
        data-pk-copy-from={@id}
      >
        <.icon name="hero-clipboard" class="w-3 h-3" /> {gettext("Copy")}
      </button>
    </div>
    """
  end

  @doc """
  The IAM policies an Amazon SES key needs, each folded away with a Copy
  button.

  `policies` names which to show (`:setup`, `:running`, `:sending`), in order.
  They are built by `PhoenixKit.AWS.IamPolicy` for this site: the resource
  names are the ones the infrastructure setup creates, and `region` is the
  connection's (a blank one leaves the placeholder `<region>` in the text).
  """
  attr :policies, :list, required: true
  attr :region, :string, default: nil

  attr :choose_region, :boolean,
    default: false,
    doc: "the page has the Region select: with no region, say to choose it there"

  attr :names, :map,
    default: nil,
    doc: "the resource names a finished setup saved (`IamPolicy.names_from_tracking/1`)"

  attr :id, :string, default: "aws-ses-policy", doc: "prefix of the DOM ids, unique per page"

  def aws_ses_policies(assigns) do
    region = if is_binary(assigns.region), do: String.trim(assigns.region), else: ""

    opts =
      [region: region, names: assigns.names] ++ project_opt(assigns.names, assigns.policies)

    documents =
      for kind <- assigns.policies, document = policy_document(kind, opts), do: document

    assigns =
      assigns
      |> assign(:region_missing, region == "" and assigns.policies != [:sending])
      |> assign(:documents, documents)

    ~H"""
    <div class="mt-3 ml-2 space-y-2">
      <details
        :for={document <- @documents}
        id={"#{@id}-#{document.kind}"}
        phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
        class="rounded-lg border border-base-300 bg-base-100"
      >
        <summary class="cursor-pointer select-none px-3 py-2 text-sm font-medium text-base-content">
          {document.title}
        </summary>
        <div class="px-3 pb-3 space-y-2">
          <p class="text-xs text-base-content/60">{document.hint}</p>
          <p :if={@region_missing and @choose_region} class="text-xs text-warning">
            {gettext(
              "No region is chosen yet. Choose the region above and the policy is filled in; until then replace <region> with your AWS region."
            )}
          </p>
          <p :if={@region_missing and not @choose_region} class="text-xs text-warning">
            {gettext(
              "No region is saved for this connection yet: replace <region> with your AWS region, or save the connection and copy the policy then."
            )}
          </p>
          <div class="relative">
            <pre
              id={"#{@id}-#{document.kind}-json"}
              class="text-xs font-mono bg-base-200 text-base-content rounded p-3 pr-20 overflow-x-auto"
            >{document.json}</pre>
            <button
              type="button"
              class="btn btn-xs btn-outline absolute top-2 right-2"
              data-pk-copy-from={"#{@id}-#{document.kind}-json"}
            >
              <.icon name="hero-clipboard" class="w-3 h-3" /> {gettext("Copy")}
            </button>
          </div>
        </div>
      </details>
    </div>
    """
  end

  # The project title is read (once) only when no names were given and a policy
  # needs them (the sending policy names no resource).
  defp project_opt(%{}, _policies), do: []

  defp project_opt(_names, policies) do
    if Enum.any?(policies, &(&1 in [:setup, :running])),
      do: [project: InfrastructureSetup.project_name()],
      else: []
  end

  defp policy_document(:setup, opts) do
    %{
      kind: :setup,
      title: gettext("Setup policy"),
      hint:
        gettext(
          "Attach this before Setup Infrastructure. It sends, creates the queues, the topic and the configuration set, and reads the queues."
        ),
      json: IamPolicy.json(IamPolicy.setup(opts))
    }
  end

  defp policy_document(:running, opts) do
    %{
      kind: :running,
      title: gettext("Running policy"),
      hint:
        gettext(
          "Replace the setup policy with this once Setup Infrastructure has succeeded. It sends and reads the queues, and can create nothing."
        ),
      json: IamPolicy.json(IamPolicy.running(opts))
    }
  end

  defp policy_document(:sending, _opts) do
    %{
      kind: :sending,
      title: gettext("Sending policy"),
      hint: gettext("All a key needs to send mail through Amazon SES."),
      json: IamPolicy.json(IamPolicy.sending())
    }
  end

  defp policy_document(_kind, _opts), do: nil
end
