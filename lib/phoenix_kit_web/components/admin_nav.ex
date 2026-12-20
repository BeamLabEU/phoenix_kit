defmodule PhoenixKitWeb.Components.AdminNav do
  @moduledoc """
  Admin navigation components for the PhoenixKit admin panel.
  Provides consistent navigation elements for both desktop sidebar and mobile drawer.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Role
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Components.AccountMenu
  alias PhoenixKitWeb.Users.MultiSession

  import PhoenixKitWeb.Components.Core.Icon
  import PhoenixKitWeb.Components.Core.ThemeController, only: [theme_controller: 1]

  @doc """
  Renders an admin navigation item with proper active state styling.

  ## Examples

      <.admin_nav_item
        href={Routes.locale_aware_path(assigns,"/admin")}
        icon="dashboard"
        label="Dashboard"
        current_path={Routes.locale_aware_path(assigns,"/admin")}
      />

      <.admin_nav_item
        href={Routes.locale_aware_path(assigns,"/admin/users")}
        icon="users"
        label="Users"
        current_path={Routes.locale_aware_path(assigns,"/admin")}
        mobile={true}
      />
  """
  attr(:href, :string, required: true)
  attr(:icon, :string, required: true)
  attr(:label, :string, required: true)
  attr(:description, :string, default: nil)
  attr(:current_path, :string, required: true)
  attr(:mobile, :boolean, default: false)
  attr(:nested, :boolean, default: false)
  attr(:disable_active, :boolean, default: false)
  attr(:exact_match_only, :boolean, default: false)
  attr(:submenu_open, :boolean, default: false)

  def admin_nav_item(assigns) do
    active =
      if assigns.disable_active,
        do: false,
        else:
          nav_item_active?(
            assigns.current_path,
            assigns.href,
            assigns.nested,
            assigns.exact_match_only
          )

    assigns = assign(assigns, :active, active)

    ~H"""
    <.link
      navigate={@href}
      class={[
        "flex items-center py-2 rounded-lg text-sm font-medium transition-colors group",
        cond do
          @active ->
            "bg-primary text-primary-content hover:bg-primary/90"

          @submenu_open ->
            "bg-base-200/50 text-base-content hover:bg-base-200 hover:text-primary"

          true ->
            "text-base-content hover:bg-base-200 hover:text-primary"
        end,
        if(@mobile, do: "w-full", else: ""),
        if(@nested, do: "pl-8 pr-3", else: "px-3")
      ]}
    >
      <%= if @nested do %>
        <%!-- Nested item with custom hero icon --%>
        <%= if String.starts_with?(@icon, "hero-") do %>
          <span class={[@icon, "w-4 h-4 mr-2 flex-shrink-0"]}></span>
          <span class="text-sm truncate">{@label}</span>
        <% else %>
          <div class="w-4 h-4 mr-2 flex-shrink-0">
            <.admin_nav_icon icon={@icon} active={@active} />
          </div>
          <span class="text-sm truncate">{@label}</span>
        <% end %>
      <% else %>
        <.admin_nav_icon icon={@icon} active={@active} />
        <span class="ml-3 font-medium truncate">{@label}</span>
      <% end %>
    </.link>
    """
  end

  @doc """
  Renders an icon for admin navigation items.
  """
  attr(:icon, :string, required: true)
  attr(:active, :boolean, default: false)

  def admin_nav_icon(assigns) do
    ~H"""
    <div class="flex items-center flex-shrink-0">
      <%= case @icon do %>
        <% "dashboard" -> %>
          <.icon name="hero-home" class="w-5 h-5" />
        <% "users" -> %>
          <.icon name="hero-users" class="w-5 h-5" />
        <% "roles" -> %>
          <.icon name="hero-shield-check" class="w-5 h-5" />
        <% "modules" -> %>
          <.icon name="hero-puzzle-piece" class="w-5 h-5" />
        <% "settings" -> %>
          <.icon name="hero-cog-6-tooth" class="w-5 h-5" />
        <% "sessions" -> %>
          <.icon name="hero-computer-desktop" class="w-5 h-5" />
        <% "live_sessions" -> %>
          <.icon name="hero-eye" class="w-5 h-5" />
        <% "referral_codes" -> %>
          <.icon name="hero-ticket" class="w-5 h-5" />
        <% "email" -> %>
          <.icon name="hero-envelope" class="w-5 h-5" />
        <% "billing" -> %>
          <.icon name="hero-banknotes" class="w-5 h-5" />
        <% "entities" -> %>
          <.icon name="hero-cube" class="w-5 h-5" />
        <% "ticket" -> %>
          <.icon name="hero-chat-bubble-left-right" class="w-5 h-5" />
        <% "ai" -> %>
          <.icon name="hero-cpu-chip" class="w-5 h-5" />
        <% "language" -> %>
          <.icon name="hero-language" class="w-5 h-5" />
        <% "crawlers" -> %>
          <.icon name="hero-bug-ant" class="w-5 h-5" />
        <% "sitemap" -> %>
          <.icon name="hero-map" class="w-5 h-5" />
        <% "document" -> %>
          <.icon name="hero-document-text" class="w-5 h-5" />
        <% "legal" -> %>
          <.icon name="hero-scale" class="w-5 h-5" />
        <% "organization" -> %>
          <.icon name="hero-building-office" class="w-5 h-5" />
        <% "storage" -> %>
          <.icon name="hero-folder" class="w-5 h-5" />
        <% "photo" -> %>
          <.icon name="hero-photo" class="w-5 h-5" />
        <% "jobs" -> %>
          <.icon name="hero-queue-list" class="w-5 h-5" />
        <% "shop" -> %>
          <.icon name="hero-shopping-bag" class="w-5 h-5" />
        <% _ -> %>
          <.icon name="hero-squares-2x2" class="w-5 h-5" />
      <% end %>
    </div>
    """
  end

  @doc """
  Renders theme controller for admin panel.
  Uses the shared theme_controller component with all themes.
  """
  attr(:mobile, :boolean, default: false)
  attr(:class, :any, default: nil, doc: "classes of the switcher's wrapper")

  def admin_theme_controller(assigns) do
    ~H"""
    <%!-- :dashboard_themes applies HERE too — hardcoding :all meant a host's
         narrowed theme list governed only the user dashboard while every
         admin page kept the full catalogue, silently. --%>
    <.theme_controller
      themes={PhoenixKit.Config.get(:dashboard_themes, :all)}
      id="admin-theme-dropdown"
      class={@class}
    />
    """
  end

  @doc """
  Renders user dropdown for top bar navigation.
  Shows user avatar with dropdown menu containing email, role, settings and logout.

  `current_host` is the host name the page is served on (no port). When the site gives
  languages domains of their own (`PhoenixKit.Handoff`), the language list sends the visitor
  to the language's domain through the cross-domain handoff; without it every entry is the
  plain language switch.

  `language_urls` is the page's own URL per language, for a page whose address differs per
  language; see `PhoenixKitWeb.Components.AccountMenu.languages/3`.
  """
  attr(:scope, :any, default: nil)
  attr(:current_path, :string, default: "")
  attr(:current_locale, :string, default: "en")
  attr(:current_host, :string, default: nil)
  attr(:language_urls, :any, default: nil)
  attr(:accounts, :list, default: [])
  attr(:multi_session_allowed?, :boolean, default: false)
  attr(:admin_edit_url, :string, default: nil)
  attr(:admin_edit_label, :string, default: nil)

  attr(:theme_menu, :boolean,
    default: false,
    doc: "adds a Theme entry (`sm:hidden`): the admin header hides its theme switcher on phones"
  )

  attr(:notifications_menu, :boolean,
    default: false,
    doc: """
    on phones (`sm:hidden`), the unread count as a badge on the avatar and a
    Notifications row to the inbox: for the admin header, which hides the bell
    there. Both follow the bell (`NotificationsBell`) through the
    `PkNotificationsCount` hook, so pass it only where the bell is rendered.
    """
  )

  def admin_user_dropdown(assigns) do
    user = Scope.user(assigns.scope)

    # Fewer than two languages is nothing to switch between, and the section
    # renders nothing. Its divider shows only when the dashboard is on.
    admin_languages =
      AccountMenu.languages(
        assigns.current_locale,
        assigns.current_host,
        assigns.language_urls
      )

    show_language_divider =
      PhoenixKit.Config.user_dashboard_enabled?() and length(admin_languages) > 1

    assigns =
      assigns
      |> assign(:user, user)
      |> assign(:admin_languages, admin_languages)
      |> assign(:show_language_divider, show_language_divider)

    ~H"""
    <%= if @scope && PhoenixKit.Users.Auth.Scope.authenticated?(@scope) do %>
      <div class="dropdown dropdown-end">
        <%!-- User Avatar Button. A <div>, not a <button>: Safari does not
             focus a tapped button, and this focus-based dropdown shows its
             menu while focus is inside. Enter or Space moves into the menu
             (`data-pk-menu-button`, phoenix_kit.js). --%>
        <div
          tabindex="0"
          role="button"
          aria-haspopup="menu"
          aria-controls="pk-admin-account-menu"
          aria-label={gettext("Account menu")}
          data-pk-menu-button
          class={
            if @notifications_menu,
              do: "cursor-pointer hover:opacity-80 transition-opacity indicator",
              else: "cursor-pointer hover:opacity-80 transition-opacity"
          }
        >
          <%!-- The bell's unread count, on phones where the bell is hidden.
               Filled and kept by the PkNotificationsCount hook; `ignore` keeps
               a patch of this menu from emptying it. The Notifications row
               says it in words. --%>
          <span
            :if={@notifications_menu}
            id="pk-admin-avatar-notifications"
            phx-hook="PkNotificationsCount"
            phx-update="ignore"
            data-pk-notifications-count
            hidden
            aria-hidden="true"
            class="indicator-item badge badge-xs badge-primary sm:hidden"
          ></span>
          <PhoenixKitWeb.Components.Core.UserInfo.user_avatar
            user={@user}
            size="md"
            class="!rounded-lg"
          />
        </div>

        <%!-- Dropdown Menu --%>
        <ul
          id="pk-admin-account-menu"
          tabindex="0"
          class="dropdown-content menu bg-base-100 rounded-box z-[60] w-64 p-2 shadow-xl border border-base-300 mt-3 max-h-[calc(100vh-5rem)] overflow-y-auto overflow-x-hidden flex-nowrap"
        >
          <%!-- User Info Header --%>
          <li class="menu-title px-4 py-2">
            <div class="flex flex-col gap-1">
              <span class="text-sm font-medium text-base-content truncate">
                {if PhoenixKit.Users.Auth.Scope.acting_user_uuid(@scope),
                  do: PhoenixKit.Users.Auth.Scope.session_display_name(@scope),
                  else: PhoenixKit.Users.Auth.Scope.user_email(@scope)}
              </span>
              <div>
                <.current_role_badge scope={@scope} />
              </div>
            </div>
          </li>

          <%!-- "Edit" into this page's admin counterpart, when the page declared
               one (`AdminEditHelper.assign_admin_edit/3`, which holds the
               permission gate). First, as in the dashboard menu. The scope
               check here is only a backstop for an assign set by hand. --%>
          <PhoenixKitWeb.Components.Core.AdminEditLink.admin_edit_link
            :if={PhoenixKit.Users.Auth.Scope.can_access_admin_area?(@scope)}
            url={@admin_edit_url}
            label={@admin_edit_label}
            variant={:menu_item}
          />

          <%!-- Settings Link. Not gated on `user_dashboard_enabled?` any --%>
          <%!-- more: the account page it points at is routed              --%>
          <%!-- unconditionally, and the old guard meant a host that       --%>
          <%!-- compiled the dashboard out left admins with no way in to   --%>
          <%!-- their own email and password.                              --%>
          <li>
            <.link
              href={Routes.locale_aware_user_settings_path(assigns)}
              class="flex items-center gap-3"
            >
              <PhoenixKitWeb.Components.Core.Icons.icon_settings class="w-4 h-4" />
              <span>{gettext("Settings")}</span>
            </.link>
          </li>

          <%!-- The bell's place on phones, where the header hides it. After
               Settings: the menu opens with Edit, then Settings. --%>
          <li :if={@notifications_menu} class="sm:hidden">
            <.link
              navigate={Routes.locale_aware_path(assigns, "/admin/notifications")}
              class="flex items-center gap-3"
            >
              <.icon name="hero-bell" class="w-4 h-4" />
              <span class="flex-1">{gettext("Notifications")}</span>
              <span
                id="pk-admin-menu-notifications-count"
                phx-hook="PkNotificationsCount"
                phx-update="ignore"
                data-pk-notifications-count
                hidden
                class="badge badge-sm badge-primary"
              ></span>
            </.link>
          </li>

          <%!-- Module tabs registered with `user_menu:` (My Orders, My Cart). --%>
          <PhoenixKitWeb.Components.UserDashboardNav.user_menu_tab_links
            scope={@scope}
            current_path={@current_path}
            current_locale={@current_locale}
          />

          <PhoenixKitWeb.Components.AccountMenu.language_section
            languages={@admin_languages}
            current_path={@current_path}
            current_locale={@current_locale}
            switch={:event}
            divider={@show_language_divider}
          />

          <%!-- The header's theme switcher, on phones, where the header
               keeps its room for the breadcrumb trail. --%>
          <PhoenixKitWeb.Components.Core.ThemeController.theme_menu_item
            :if={@theme_menu}
            themes={PhoenixKit.Config.get(:dashboard_themes, :all)}
            id="pk-admin-menu-theme"
            class="sm:hidden"
          />

          <PhoenixKitWeb.Components.Core.OrganizationSwitcher.organization_switcher
            id="admin-organization-switcher"
            scope={@scope}
            current_path={@current_path}
            current_locale={assigns[:current_locale]}
          />
          <PhoenixKitWeb.Components.Core.RoleSwitcher.role_switcher
            id="admin-role-switcher-menu"
            scope={@scope}
            current_path={@current_path}
            current_locale={@current_locale}
          />

          <PhoenixKitWeb.Components.AccountMenu.accounts_section
            :if={@multi_session_allowed?}
            scope={@scope}
            accounts={@accounts}
            current_path={@current_path}
            current_locale={@current_locale}
            modal_id="pk-add-account-modal"
          />

          <PhoenixKitWeb.Components.AccountMenu.go_offline_item
            id="pk-admin-go-offline"
            scope={@scope}
          />

          <div class="divider my-0"></div>

          <%!-- Log Out Link --%>
          <li>
            <.link
              href={Routes.locale_aware_path(assigns, "/users/log-out")}
              method="delete"
              class="flex items-center gap-3 text-error hover:bg-error hover:text-error-content"
            >
              <PhoenixKitWeb.Components.Core.Icons.icon_logout class="w-4 h-4" />
              <span>{gettext("Log out")}</span>
            </.link>
          </li>
          <%= if @multi_session_allowed? and length(@accounts) > 1 do %>
            <li>
              <.link
                href={Routes.locale_aware_path(assigns, "/users/log-out") <> "?all=1"}
                method="delete"
                class="flex items-center gap-3 text-error hover:bg-error hover:text-error-content"
              >
                <PhoenixKitWeb.Components.Core.Icons.icon_logout class="w-4 h-4" />
                <span>{gettext("Log out from all accounts")}</span>
              </.link>
            </li>
          <% end %>
        </ul>
      </div>

      <PhoenixKitWeb.Components.AccountMenu.add_account_modal
        :if={@multi_session_allowed?}
        id="pk-add-account-modal"
        current_path={@current_path}
        current_locale={@current_locale}
      />
    <% else %>
      <%!-- Not Authenticated - Show Login Button --%>
      <.link
        href={Routes.locale_aware_path(assigns, "/users/log-in")}
        class="btn btn-primary btn-sm"
      >
        {gettext("Login")}
      </.link>
    <% end %>
    """
  end

  @doc """
  Renders user information section for admin panel sidebar.
  Shows current user email and role information.
  """
  attr(:scope, :any, default: nil)

  def admin_user_info(assigns) do
    user = Scope.user(assigns.scope)

    assigns =
      assigns
      |> assign(:user, user)

    ~H"""
    <%= if @scope && PhoenixKit.Users.Auth.Scope.authenticated?(@scope) do %>
      <div class="bg-base-200 rounded-lg p-3 text-sm">
        <div class="flex items-center gap-2 mb-2">
          <PhoenixKitWeb.Components.Core.UserInfo.user_avatar
            user={@user}
            size="sm"
            class="!rounded-md"
          />
          <div class="flex-1 min-w-0">
            <div class="truncate text-xs font-medium text-base-content">
              {if PhoenixKit.Users.Auth.Scope.acting_user_uuid(@scope),
                do: PhoenixKit.Users.Auth.Scope.session_display_name(@scope),
                else: PhoenixKit.Users.Auth.Scope.user_email(@scope)}
            </div>
            <.current_role_badge scope={@scope} />
          </div>
        </div>

        <div class="flex gap-1">
          <.link
            href={Routes.locale_aware_user_settings_path(assigns)}
            class="btn btn-ghost btn-xs flex-1"
          >
            <PhoenixKitWeb.Components.Core.Icons.icon_settings class="w-3 h-3" />
          </.link>

          <.link
            href={Routes.locale_aware_path(assigns, "/users/log-out")}
            method="delete"
            class="btn btn-ghost btn-xs flex-1 text-error hover:bg-error hover:text-error-content"
          >
            <PhoenixKitWeb.Components.Core.Icons.icon_logout />
          </.link>
        </div>
      </div>
    <% else %>
      <div class="bg-base-200 rounded-lg p-3 text-center text-sm">
        <div class="text-base-content/70 mb-2">{gettext("Not authenticated")}</div>
        <.link
          href={Routes.locale_aware_path(assigns, "/users/log-in")}
          class="btn btn-primary btn-sm w-full"
        >
          {gettext("Login")}
        </.link>
      </div>
    <% end %>
    """
  end

  # Helper function to determine if navigation item is active
  defp nav_item_active?(current_path, href, _nested, exact_match_only) do
    current_parts = parse_admin_path(current_path)
    href_parts = parse_admin_path(href)

    # Base matching: exact, tab, or parent match
    base_matches =
      exact_match?(current_parts, href_parts) or
        tab_match?(current_parts, href_parts) or
        parent_match?(current_parts, href_parts)

    # For exact_match_only items (like Dashboard), skip hierarchical matching
    # For all other items (including nested), use hierarchical matching
    # This allows nested items like Products to be active on /products/:id/edit
    if exact_match_only do
      base_matches
    else
      base_matches or hierarchical_match?(current_parts, href_parts)
    end
  end

  defp hierarchical_match?(current_parts, href_parts) do
    String.starts_with?(current_parts.base_path, href_parts.base_path <> "/")
  end

  # Check if paths match exactly
  defp exact_match?(current_parts, href_parts) do
    href_parts.base_path == current_parts.base_path &&
      is_nil(href_parts.tab) &&
      is_nil(current_parts.tab)
  end

  # Check if tab-specific paths match
  defp tab_match?(current_parts, href_parts) do
    href_parts.base_path == current_parts.base_path &&
      href_parts.tab == current_parts.tab
  end

  # Check if parent page matches when on a tab
  defp parent_match?(current_parts, href_parts) do
    href_parts.base_path == current_parts.base_path &&
      is_nil(href_parts.tab) &&
      not is_nil(current_parts.tab)
  end

  # Helper function to parse admin path into components
  defp parse_admin_path(path) when is_binary(path) do
    # Matching is about the PATH. Strip the query AND the fragment — a
    # module that publishes its full URL into `:url_path` (so the language
    # switcher can preserve state) hands this a path with either attached,
    # and `Tab.normalize_path/1` strips both (2026-08-31).
    [path_part | _] = String.split(path, ["?", "#"], parts: 2)

    # Get dynamic prefix and normalize paths
    prefix = PhoenixKit.Config.get_url_prefix()
    # Canonical, because `canonical_admin_path/1` below has already put the
    # path back into canonical spelling.
    admin_prefix = if prefix == "/", do: "/admin", else: "#{prefix}/admin"

    base_path =
      path_part
      |> String.replace_prefix(prefix, "")
      |> strip_locale_segment()
      # Canonicalise first: on a host that renamed the admin area the incoming
      # path says `/backoffice/...`, and both strips below are written against
      # the canonical name.
      |> Routes.canonical_admin_path()
      |> String.replace_prefix(admin_prefix, "")
      |> String.replace_prefix("/admin", "")
      |> case do
        # Only treat exact empty paths as dashboard (for /admin)
        "" -> ""
        "/" -> ""
        path -> String.trim_leading(path, "/")
      end

    # Extract tab parameter if present
    tab =
      if String.contains?(path, "?tab=") do
        path
        |> String.split("?tab=")
        |> List.last()
        |> String.split(["&", "#"])
        |> List.first()
      else
        nil
      end

    %{base_path: base_path, tab: tab}
  end

  defp parse_admin_path(_), do: %{base_path: "dashboard", tab: nil}

  defp strip_locale_segment(path) do
    case String.split(path, "/", parts: 3) do
      ["", locale, rest] when rest != "" ->
        if locale_candidate?(locale) do
          "/" <> rest
        else
          path
        end

      _ ->
        path
    end
  end

  defp locale_candidate?(locale) do
    # Match both base language codes (en) and full dialect codes (en-US)
    Regex.match?(~r/^[a-z]{2,3}(-[A-Za-z]{2,4})?$/i, locale)
  end

  # Badge naming the role of the account that is *currently active* — which,
  # after an account switch, is not the account that opened the stack.
  #
  # Shares `MultiSession.role_label/1` with the account list below it so the
  # two can never disagree. The header badge used to derive its own label from
  # `Scope.can_access_admin_area?/1`, but that gate is true for Owner, Admin
  # *or any single permission holder* — so a Client, who holds `client_portal`,
  # was labelled "Admin", and custom roles were flattened into the same bucket.
  attr :scope, :map, required: true

  defp current_role_badge(assigns) do
    system = Role.system_roles()

    # Read the names the scope already loaded rather than re-querying: this
    # renders on every admin page, twice. `cached_roles` is nil only for a
    # scope built without a user, which the caller has already excluded.
    label =
      case assigns.scope do
        %{cached_roles: [_ | _] = roles} -> MultiSession.role_label_from_roles(roles)
        _ -> system.user
      end

    variant =
      cond do
        label == system.owner -> "badge-error"
        label == system.admin -> "badge-warning"
        true -> "badge-ghost"
      end

    assigns =
      assigns |> assign(:label, shown_label(assigns.scope, label)) |> assign(:variant, variant)

    ~H"""
    <div class={["badge badge-xs", @variant]}>{@label}</div>
    """
  end

  # The scope already holds the records, so a translated label costs no query.
  defp shown_label(%{role_records: records}, name) when is_list(records) do
    Roles.display_name(Enum.find(records, %{name: name}, &(&1.name == name)))
  end

  defp shown_label(_scope, name), do: Roles.display_name(%{name: name})
end
