defmodule PhoenixKitWeb.Live.Settings.ApiGuidePanel do
  @moduledoc """
  The "API guide" tab of Settings -> API (`?tab=guide`): how a program or an AI agent
  connects to the admin API with a key. Read-only, no events; generated from the live
  tool registry, so a tool or a module added later shows up without an edit here.

  `assign_guide/1` puts everything the tab shows into one `:guide` assign and
  `api_guide_panel/1` renders it. `PhoenixKitWeb.Live.Settings.Api` builds it each time
  the tab is opened, not at mount, so the other tabs do not pay for the tool registry,
  and the status of the switches is the current one. The tab is gated like the page,
  by the `api` permission.

  ## What the guide must never hold

  A key. Every snippet carries the placeholder `<your key>` (or, for VS Code, an
  `inputs` prompt that keeps the key out of the file), and the guide warns that a key
  must not be committed. The guide reads no key and no token from anywhere. The section
  "Connect with a sign-in (OAuth)" has no key at all: its snippets name the server and its
  address, and the sign-in happens in the browser.

  ## The OAuth section

  Built from `PhoenixKit.API.OAuth.Status` (the addresses are the ones the discovery
  documents publish, the MCP address included: the resource a token is made for, which can differ
  from the base URL below) and shown whether or not OAuth is on, with a note and a link to the
  switch while it is off. The table of clients says plainly which connection was checked
  against a live client and which only against the client's published documents. It also tells
  who may approve an application that is not on the list of allowed hosts, what the waiting
  application gets, the email about a new connection and the setting that ends personal keys and
  connections when a password is changed; change that text together with the code it describes
  (`PhoenixKit.API.OAuth.ClientPolicy`, `PhoenixKit.API.OAuth.Grants`,
  `PhoenixKit.API.OAuth.ConnectedMail`, `PhoenixKit.API.Keys.revoke_all_for_password_change/2`).

  ## Where the numbers come from

  The base URL is `PhoenixKit.Utils.Routes.base_url/0` (a LiveView has no conn, and on a
  site with several domains every domain serves the same API). The tools are
  `PhoenixKit.API.Registry.visible_tools(:admin, :all)`, grouped by the display name of
  the module that declared them (`c:PhoenixKit.Module.module_name/0`); core's own
  `system.*` tools have no module and go under "Core". The error table is
  `PhoenixKit.API.Problem.statuses/0` with `PhoenixKit.API.MCP.Shape.advice/1`.
  """
  use PhoenixKitWeb, :html

  alias PhoenixKit.API.ClientName
  alias PhoenixKit.API.Config
  alias PhoenixKit.API.ControlFields
  alias PhoenixKit.API.FlowConfig
  alias PhoenixKit.API.MCP.Names
  alias PhoenixKit.API.MCP.Shape
  alias PhoenixKit.API.OAuth.Grants
  alias PhoenixKit.API.OAuth.Status
  alias PhoenixKit.API.Paths
  alias PhoenixKit.API.Problem
  alias PhoenixKit.API.Registry
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Json
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.ProfileSettingsTabs

  @key_placeholder "<your key>"

  @doc "Renders the guide from the `:guide` assign that `assign_guide/1` builds."
  attr :guide, :map, required: true
  def api_guide_panel(assigns)

  embed_templates "api_guide_panel.html"

  @doc "Builds the guide into the `:guide` assign."
  @spec assign_guide(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def assign_guide(socket) do
    base = Routes.base_url()
    rest = base <> Routes.path(Paths.rest_path(:admin))
    mcp = base <> Routes.path(Paths.mcp_path(:admin))
    name = server_name(Settings.get_project_title())

    assign(socket, :guide, %{
      settings_path: Routes.path("/admin/settings/api"),
      approvals_path: Routes.path("/admin/approvals"),
      personal_keys_path: ProfileSettingsTabs.path("api-keys"),
      admin_enabled: Config.admin_enabled?(),
      public_enabled: Config.public_enabled?(),
      mcp_enabled: Config.mcp_enabled?(),
      base_url: base,
      rest_url: rest,
      mcp_url: mcp,
      openapi_url: rest <> "/openapi.json",
      claude_code_command: claude_code_command(name, mcp),
      cursor_config: cursor_config(name, mcp),
      vscode_config: vscode_config(name, mcp),
      oauth: oauth(name),
      tool_groups: tool_groups(),
      confirm_ttl_seconds: FlowConfig.confirm_ttl_seconds(),
      confirm_batch_over: FlowConfig.confirm_batch_over(),
      approval_ttl_hours: FlowConfig.approval_ttl_hours(),
      idempotency_ttl_hours: FlowConfig.idempotency_ttl_hours(),
      errors: errors()
    })
  end

  # ── Snippets ─────────────────────────────────────────────────────

  # The public server of the same site is named after the project too, so this one
  # carries a suffix and the two can sit in one client.
  defp server_name(project_title), do: ClientName.slug(project_title) <> "-admin"

  # `--header` takes any number of values, so it must follow the URL or the URL
  # would be read as a header. The default scope is `local`: the key stays out of
  # the shared project file.
  defp claude_code_command(name, url) do
    "claude mcp add --transport http #{name} #{shell_quote(url)} " <>
      "--header #{shell_quote("Authorization: Bearer " <> @key_placeholder)}"
  end

  defp cursor_config(name, url) do
    json(%{
      "mcpServers" => %{
        name => %{"url" => url, "headers" => %{"Authorization" => "Bearer " <> @key_placeholder}}
      }
    })
  end

  defp vscode_config(name, url) do
    input_id = name <> "-key"

    json(%{
      "inputs" => [
        %{
          "type" => "promptString",
          "id" => input_id,
          "description" => "API key",
          "password" => true
        }
      ],
      "servers" => %{
        name => %{
          "type" => "http",
          "url" => url,
          "headers" => %{"Authorization" => "Bearer ${input:#{input_id}}"}
        }
      }
    })
  end

  # No key and no header: the client finds the sign-in from the 401 answer of the server. The
  # address is the resource the discovery documents publish (the canonical origin), not the base
  # URL of the snippets above: a token is accepted only for that resource, so a client that
  # connects through another address of the site is refused after the sign-in.
  defp oauth(name) do
    report = Status.report()
    url = Keyword.fetch!(report.urls, :resource)

    %{
      enabled: report.oauth_enabled,
      dcr_enabled: report.dcr_enabled,
      settings_path: Routes.path("/admin/settings/api?tab=oauth"),
      mcp_url: url,
      metadata_url: Keyword.fetch!(report.urls, :protected_resource_metadata),
      server_metadata_url: Keyword.fetch!(report.urls, :authorization_server_metadata),
      approval_days: Grants.approval_days(),
      claude_code_command: "claude mcp add --transport http #{name} #{shell_quote(url)}",
      matrix: oauth_matrix()
    }
  end

  # The table "Which clients were checked". What is known of each client is here and nowhere else
  # (the template only prints it); `status` is the one fact that changes when a client is first
  # tried against a live installation, and `status_text/1` is the only place that words it.
  defp oauth_matrix do
    [
      %{
        id: "claude",
        name: "Claude",
        connects_by: gettext("Metadata document"),
        known: [gettext("Document and return address read")],
        status: :not_tried
      },
      %{
        id: "chatgpt",
        name: "ChatGPT",
        connects_by: gettext("Metadata document"),
        known: [gettext("Document read"), gettext("Depends on the plan")],
        status: :not_tried
      },
      %{
        id: "claude-code",
        name: "Claude Code",
        connects_by: gettext("Self-registration of applications"),
        known: [],
        status: :not_tried
      },
      %{
        id: "inspector",
        name: "MCP Inspector",
        connects_by: gettext("Self-registration of applications"),
        known: [],
        status: :not_tried
      },
      %{
        id: "cursor",
        name: "Cursor, VS Code, Codex",
        connects_by: gettext("A key, as above"),
        known: [],
        status: :not_promised
      }
    ]
  end

  defp status_text(:not_tried), do: gettext("Not yet tried live")
  defp status_text(:not_promised), do: gettext("OAuth is not promised; use a key")

  defp json(term), do: Json.encode_pretty!(term)

  defp shell_quote(text), do: "'" <> String.replace(text, "'", "'\\''") <> "'"

  # ── Tools ────────────────────────────────────────────────────────

  # Core's own tools first, then the modules by display name.
  defp tool_groups do
    :admin
    |> Registry.visible_tools(:all)
    |> Enum.group_by(&group_of/1, &tool_row/1)
    |> Enum.map(fn {{key, label}, rows} ->
      %{
        key: key,
        dom_id: "guide-tools-group-" <> Regex.replace(~r/[^A-Za-z0-9_-]/, key, "-"),
        label: label,
        tools: Enum.sort_by(rows, & &1.name)
      }
    end)
    |> Enum.sort_by(&{&1.key != "core", String.downcase(&1.label)})
  end

  defp group_of(%{module: nil}), do: {"core", gettext("Core")}

  defp group_of(%{module: module}),
    do: {module_text(module, :module_key), module_text(module, :module_name)}

  defp module_text(module, function) do
    if Code.ensure_loaded?(module) and function_exported?(module, function, 0) do
      module |> apply(function, []) |> to_string()
    else
      inspect(module)
    end
  rescue
    _error -> inspect(module)
  end

  defp tool_row(tool) do
    %{
      name: tool.name,
      mcp_name: Names.to_mcp(tool.name),
      dom_id: "guide-tool-" <> String.replace(tool.name, ".", "-"),
      title: if(tool.title != tool.name, do: tool.title),
      scope: tool.scope,
      writes?: ControlFields.write_tool?(tool),
      confirms?: tool.danger != nil
    }
  end

  # ── Errors ───────────────────────────────────────────────────────

  defp errors do
    Problem.statuses()
    |> Enum.sort_by(fn {code, status} -> {status, Atom.to_string(code)} end)
    |> Enum.map(fn {code, status} ->
      %{code: Atom.to_string(code), status: status, advice: Shape.advice(code)}
    end)
  end
end
