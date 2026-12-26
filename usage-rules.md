# PhoenixKit Usage Rules

PhoenixKit is a foundation for building your Elixir Phoenix apps — SaaS, social networks, ERP systems, marketplaces, internal tools, AI-powered apps, community platforms, and more. It provides authentication, authorization, admin interfaces, and email tracking out of the box.

## What PhoenixKit Provides

### User Authentication & Authorization
- Complete user registration, login, and logout flows
- Password and magic link (passwordless) authentication
- Email confirmation workflow
- Password reset functionality
- Session management with secure tokens (60-day sliding expiry from last use)
- Role-based access control with Owner, Admin, and User roles
- Custom role creation and management
- Passkeys (WebAuthn) support
- Cross-domain handoff for signing in across hosts

### Database Tables
- Uses `phoenix_kit_users` table (not `users`) for all user data
- Manages `phoenix_kit_users_tokens` for authentication tokens (supports magic link registration with a null `user_uuid`)
- Provides `phoenix_kit_user_roles` and `phoenix_kit_user_role_assignments` for RBAC
- Manages OAuth providers with `phoenix_kit_user_oauth_providers`
- System settings in `phoenix_kit_settings` table with key/value storage
- Activity feed in `phoenix_kit_activities` and notifications in `phoenix_kit_notifications`
- API keys in `phoenix_kit_api_keys`, confirmations in `phoenix_kit_api_confirmations`

> Many feature modules (referrals, emails, billing, posts, shopping, etc.) live in
> standalone `phoenix_kit_*` packages, not in core. Core's migration chain still
> creates their tables as a leftover, but the features and their admin pages are
> provided by those packages. See `PhoenixKit.Migrations.ModuleOwnedTables` for
> the ownership map.

### Admin Backend
> The `admin` segment is `admin_path` and the mount prefix is `url_prefix`;
> both are configurable, so the URLs below are canonical defaults, not
> constants. In code always write the canonical `/admin/...` and pass it
> through `PhoenixKit.Utils.Routes.path/1` (or `<.pk_link>`), which applies
> whatever the host configured. Never hardcode the configured values.

- Built-in admin dashboard at `/admin`
- User management at `/admin/users`
- Role management at `/admin/users/roles`
- Permission matrix at `/admin/users/permissions`
- Session management at `/admin/users/sessions` and `/admin/users/live_sessions`
- Activity feed at `/admin/activity`
- Notifications at `/admin/notifications`
- Media library at `/admin/media` and `/admin/libraries`
- Settings overview at `/admin/settings` (searchable; sections are subtabs)
- General settings at `/admin/settings/general`
- User settings at `/admin/settings/users`
- Authorization settings at `/admin/settings/authorization`
- Website access gate at `/admin/settings/website-access`
- Integrations at `/admin/settings/integrations`
- Machine API at `/admin/settings/api` (keys, service users, approvals, guide)
- Languages at `/admin/settings/languages`
- Email sending at `/admin/settings/email-sending` (preview of all system emails)
- Modules manager at `/admin/modules`

### Languages (core, always on)
- Multilingual support with database-driven language configuration
- Language management with enable/disable per language
- Locale-aware routing with dynamic locale prefixes (the language lives in the URL, never in the session)
- Admin interface at `/admin/settings/languages`
- Key functions: `Languages.enabled?/0`, `Languages.get_enabled_languages/0`,
  `Languages.primary_language_code/0`, `Languages.display_name/2`
- Module: `PhoenixKit.Modules.Languages`

> ⚠️ When the language switch is off, `get_default_language/0` returns `nil`.
> Always use `primary_language_code/0` for the site's language — it never
> returns nil. A menu or switcher reads `get_enabled_languages/0`, never
> `get_display_languages/0`.

### Email System
- Code-defined email templates via `PhoenixKit.Email.Catalog` (core templates + module-contributed)
- Admin preview of every email the system sends at `/admin/settings/email-sending/preview`
- Email sending configuration at `/admin/settings/email-sending`
- Bulk send profiles at `/admin/settings/emails-bulk`
- Transactional email tracking, metrics and blocklist live in the standalone `phoenix_kit_emails` package

### Settings Management
- Global application settings storage (`phoenix_kit_settings`)
- Timezone and time format configuration
- Extensible key-value settings system
- Settings sections are declared as subtabs — modules and hosts add their own without touching core

### Authentication Scopes (on_mount hooks)
PhoenixKit provides these `on_mount` hooks via `PhoenixKitWeb.Users.Auth`:

| Hook | Purpose |
|---|---|
| `:phoenix_kit_mount_current_scope` | Loads user + scope if authenticated, allows anonymous |
| `:phoenix_kit_mount_current_user` | Loads user only (no scope struct) |
| `:phoenix_kit_ensure_authenticated_scope` | Requires authentication, redirects to login if not |
| `:phoenix_kit_ensure_authenticated` | Requires authentication (user only, no scope) |
| `:phoenix_kit_redirect_if_authenticated_scope` | Redirects authenticated users away (with scope) |
| `:phoenix_kit_redirect_if_user_is_authenticated` | Redirects authenticated users away (user only) |
| `:phoenix_kit_ensure_admin` | Requires admin role |
| `:phoenix_kit_ensure_owner` | Requires owner role |
| `:phoenix_kit_admin_layout` | Admin chrome without the gate (gating belongs to the view) |
| `{:phoenix_kit_ensure_module_access, key}` | Requires a module permission key |
| `{:phoenix_kit_require, requirement}` | Check-only: reads the scope a session-level mount already placed |

### Integration Points
- Uses your existing Ecto repository
- Integrates with Phoenix router via `phoenix_kit_routes()`
- Optional layout integration with your app's layouts
- Configurable URL prefix for all routes

### Dashboard Context Selectors (USE THIS - DON'T BUILD CUSTOM)

PhoenixKit has a **built-in context selector system** for switching between organizations, teams, projects, workspaces, etc. **DO NOT build custom dropdowns** for context switching - use this instead.

**Single Selector:**
```elixir
# config/config.exs
config :phoenix_kit, :dashboard_context_selector,
  loader: {MyApp.Orgs, :list_for_user},      # (user_uuid) -> list of items
  display_name: fn org -> org.name end,       # How to display each item
  id_field: :uuid,                            # Field to use as UUID
  label: "Organization",                      # Label in UI
  icon: "hero-building-office",               # Heroicon name
  position: :header,                          # :header or :sidebar
  sub_position: :start                        # :start or :end
```

**Multiple Selectors with Dependencies (e.g., Org → Project):**
```elixir
config :phoenix_kit, :dashboard_context_selectors, [
  %{
    key: :organization,
    loader: {MyApp.Orgs, :list_for_user},
    display_name: fn org -> org.name end,
    label: "Organization",
    icon: "hero-building-office",
    position: :header,
    sub_position: :start,
    priority: 100
  },
  %{
    key: :project,
    depends_on: :organization,                 # Parent selector
    loader: {MyApp.Projects, :list_for_org},   # (user_id, parent_context) -> list
    display_name: fn p -> p.name end,
    label: "Project",
    icon: "hero-folder",
    position: :header,
    sub_position: :end,
    priority: 200,
    on_parent_change: :reset                   # :reset, :keep, or {:redirect, "/path"}
  }
]
```

**Accessing in LiveViews:**
```elixir
# Single selector
context = socket.assigns.current_context

# Multiple selectors
org = socket.assigns.current_contexts_map[:organization]
project = socket.assigns.current_contexts_map[:project]
```

**Dynamic Tabs based on Context:**
```elixir
config :phoenix_kit, :dashboard_context_selector,
  # ... other options ...
  tab_loader: {MyApp.Contexts, :get_tabs_for_context}  # Returns tab definitions
```

### Admin Pages: Navigation and Components (USE THESE - DON'T BUILD CUSTOM)

Before you build navigation or a UI pattern in a module or host app, check
this section. Core already has most of what an admin page needs, and a
hand-rolled copy drifts from the rest of the admin: it looks different, it
misses compact mode, translations, dark themes and accessibility, and the
next fix to the real component never reaches it.

- **If you are unsure whether core supports something, read the component's
  `@moduledoc` before you build around it.** Every component below is in
  `lib/phoenix_kit_web/components/core/<file>.ex` (or the path given) and
  documents itself with examples.
- **A module's own older pages are not the standard; core is.** Copying a
  pattern from elsewhere in the same module is how a hand-rolled one spreads.

**Separate pages of one section → sidebar subtabs, not a tab bar on the page.**
A module's `admin_tabs/0` returns `%PhoenixKit.Dashboard.Tab{}` structs; a tab
with `parent:` is a subtab. The admin sidebar nests up to three levels:
section → subtab → sub-subtab. A subtab that only groups others has no
`live_view`, links to its first child, and is not lit while a child is open:

```elixir
def admin_tabs do
  [
    %Tab{id: :admin_projects, label: "Projects", path: "projects", icon: "hero-folder",
         priority: 600, level: :admin, permission: "projects",
         subtab_display: :when_active, highlight_with_subtabs: false,
         live_view: {MyModule.Web.ProjectsLive, :index}},
    # the middle level: a group with no page of its own
    %Tab{id: :admin_projects_api_keys, label: "API keys", path: "projects/api-keys",
         icon: "hero-key", priority: 610, level: :admin, permission: "projects",
         parent: :admin_projects, match: :prefix,
         subtab_display: :when_active, redirect_to_first_subtab: true,
         highlight_with_subtabs: false},
    %Tab{id: :admin_projects_api_keys_list, label: "Keys", path: "projects/api-keys",
         icon: "hero-key", priority: 611, level: :admin, permission: "projects",
         parent: :admin_projects_api_keys, match: :exact,
         live_view: {MyModule.Web.ApiKeysLive, :index}},
    %Tab{id: :admin_projects_api_keys_usage, label: "Usage", path: "projects/api-keys/usage",
         icon: "hero-chart-bar", priority: 612, level: :admin, permission: "projects",
         parent: :admin_projects_api_keys, match: :exact,
         live_view: {MyModule.Web.ApiKeysLive, :usage}}
  ]
end
```

Routes are generated from tabs with a `live_view`, in declaration order: put
literal paths (`projects/api-keys/usage`) before parameterised ones
(`projects/:id`), or the parameter takes them. A tab with `visible: false`
gets a route but no sidebar entry (a detail page, a redirect). Options:
`lib/phoenix_kit/dashboard/tab.ex` and `lib/phoenix_kit/dashboard/README.md`.

**Views within one page** (one URL, several panels, or `?tab=` in the query)
→ `<.nav_tabs>` (`nav_tabs.ex`), with `navigate` / `patch` links or an
`on_change` event.

| Need | Use | File |
|---|---|---|
| Page title, back link, actions | `<.admin_page_header>` | `admin_page_header.ex` |
| A table | `<.table_default>` with `sort_header_cell`, `search_toolbar`; `<.empty_state>` for no rows | `table_default.ex`, `empty_state.ex` |
| Row actions, a clickable row | `<.table_row_menu>`, `<.row_link>`, `<.context_menu>` | `table_row_menu.ex`, `row_link.ex`, `context_menu.ex` |
| Select rows and act on them | `<.bulk_select_*>`, `<.bulk_actions_toolbar>` | `bulk_select.ex` |
| Choose and order columns | `<.column_settings_modal>` | `column_settings.ex` |
| Drag to reorder | `<.sortable_tbody>` / `<.sortable_row>`, `<.draggable_list>` | `sortable.ex`, `draggable_list.ex` |
| Paging, a sort bar | `<.pagination>`, `<.load_more>`, `<.sort_selector>` | `pagination.ex`, `sort_selector.ex` |
| Form fields | `<.input>`, `<.select>`, `<.textarea>`, `<.checkbox>`, `<.date_input>` (site date format), `<.decimal_input>` (comma and dot) | `input.ex`, `select.ex`, … |
| Search a source and pick an entry | `<.search_picker>` | `search_picker.ex` |
| Form layout and saving | `<.form_section>`, `<.form_actions>`, `<.save_button>` | `form_section.ex`, `form_actions.ex`, `save_button.ex` |
| Charts | `<.bar_chart>` (stacked with `parts:`, fixed scale with `y_max`), `<.line_chart>`, `<.sparkline>`, `<.chart_lanes>` | `chart.ex`, `chart_lanes.ex` |
| Figures and states | `<.stat_card>`, `<.hero_stat_card>`, `<.status_dot>`, the badges | `stat_card.ex`, `hero_stat_card.ex`, `status_dot.ex`, `badge.ex` |
| Times and durations | `<.time_ago>`, `<.duration_display>`, `<.age_badge>` | `time_display.ex` |
| One day at a time, in the URL | `<.date_nav>` | `date_nav.ex` |
| Dialogs and pop-overs | `<.modal>`, `<.resizable_modal>` (the person drags its edges), `<.confirm_modal>`, `<.alert_modal>`, `<.popover_panel>` | `modal.ex`, `resizable_modal.ex`, `popover_panel.ex` |
| Collapsible section | `<.accordion>` | `accordion.ex` |
| Switch to a sibling from the breadcrumb | `<.crumb_switcher>` | `crumb_switcher.ex` |
| A slice of the Activity log | `<.activity_list>` | `activity_list.ex` |
| Internal links (prefix and locale applied) | `<.pk_link>` / `Routes.path/1` | `pk_link.ex` |
| Switching organization / team / project | the context selector, above | config |

If core really has nothing for it, build it as a component in your module
(see "Component-Based Helpers" below), and say in its `@moduledoc` what you
checked in core, so the next person can tell whether that has changed.

### Dashboard Theme Switcher

Built-in theme switcher with 35+ daisyUI themes. Auto-renders in dashboard header.
Exactly two concrete themes (one light, one dark) render as a sun/moon toggle
instead of a dropdown.

```elixir
# Limit available themes
config :phoenix_kit, dashboard_themes: ["system", "light", "dark", "nord", "dracula"]
```

### Caching System
- Built-in caching functionality for frequently accessed data (`PhoenixKit.Cache`)
- Module-based cache organization
- `PhoenixKit.Cache.remember(cache, key, fun, until: …)` — get-or-compute with wall-clock expiry

### Utilities
- Repository helpers for common database operations
- Location tracking for user registrations (IP, country, region, city) via `PhoenixKit.Utils.Geolocation`
- PubSub integration for real-time updates
- `PhoenixKit.Utils.Routes` — `path/1`, `url/1`, `local_path?/1` (the only redirect guard), `post_auth_path/1`, `return_to_query/1`
- `PhoenixKit.Utils.IpAddress.extract_from_conn/1` — client IP behind proxies

## Important Conventions

### URL Prefix and Navigation

**NEVER hardcode PhoenixKit paths.** Use prefix helpers:

| Scenario | Use |
|---|---|
| Template links | `<.pk_link navigate="/path">` or `patch` |
| LV navigate/patch | `Routes.path("/path")` |
| Controller redirect | `Routes.path("/path")` |
| Email URLs | `Routes.url("/path")` |

```elixir
alias PhoenixKit.Utils.Routes
push_navigate(socket, to: Routes.path("/admin"))
url = Routes.url("/users/confirm/#{token}")
```

```heex
<.pk_link navigate="/admin">Admin</.pk_link>
<.pk_link_button navigate="/admin/users" variant="primary">Manage Users</.pk_link_button>
```

**The admin segment is renameable** — `config :phoenix_kit, admin_path: "/backoffice"`
moves the whole admin area. `/admin` stays the canonical name in code; never
write the configured value anywhere. Use `Routes.admin_area_path?/1` to ask
whether a real URL lands in the admin area, not `String.contains?(path, "/admin/")`.

**The language lives in the URL — never in the session.** Every localized page
is served at a URL that carries its language (`/et/products`; the default
language may be prefixless). Session-locale routing is unsupported by design.

### Redirect Guards

- **`Routes.local_path?/1` is the only redirect guard** — rejects `//`, `/\`,
  and ASCII control characters. Every LiveView `redirect(to: ...)` of
  user-influenced input MUST go through it.
- **Post-auth destination:** one resolver, `Routes.post_auth_path/1`.
  Precedence: explicit `return_to` > `after_registration_path` >
  `after_login_path` > `/admin`.

### Database References
- Always reference `phoenix_kit_users` when creating foreign keys to users
- Users are keyed by `uuid`, and the foreign-key column is `user_uuid`. Name the
  column and the type, since the defaults (`id`, a bigint) match nothing:
  `add :user_uuid, references(:phoenix_kit_users, column: :uuid, type: :uuid, on_delete: :delete_all)`
- New migrations use `uuid_generate_v7()` (NOT `gen_random_uuid()`)
- Schemas use `@primary_key {:uuid, UUIDv7, autogenerate: true}`

### OAuth Authentication
- OAuth providers support (Google, GitHub, Facebook) using Ueberauth
- Runtime control via admin settings (`oauth_enabled`)
- Automatic account linking by email address
- OAuth provider management per user in database
- Access routes: `/users/auth/:provider` and `/users/auth/:provider/callback`
- Referral code support via query params (when the referrals package is installed)
- OAuth buttons automatically hide when disabled in settings
- Database table: `phoenix_kit_user_oauth_providers`

> Note: `ueberauth_apple` is not included (unmaintained upstream). The
> supported provider list in `OAuthProvider` is broader than the bundled deps;
> a host adds its own Ueberauth strategy deps as needed.

### Magic Link Registration
- Passwordless two-step registration via email
- Magic link request at `/users/register/magic-link`
- Registration completion at `/users/register/complete/:token`
- Sign-in magic link at `/users/magic-link` (verify at `/users/magic-link/:token`)
- Configurable expiry time
- Automatic email verification on completion
- The tokens table allows a null `user_uuid` for the magic_link_registration context

### User Access
- Access current user via `@phoenix_kit_current_scope` assign in LiveViews
- Use `PhoenixKit.Users.Auth.Scope` module for scope queries
- Never create custom authentication - always use PhoenixKit

### Role Management
- Check roles with `PhoenixKit.Users.Roles.user_has_role?/2`
- Assign roles with `PhoenixKit.Users.Roles.assign_role/4` and `promote_to_admin/3`.
  The third argument is only who is credited with the change; the check of
  who may hand out the role runs on `actor:`, and without it the call is
  the system's and nothing is checked:
  `Roles.assign_role(user, "Editor", admin, actor: admin)`
- Who may hand out a role is decided by `Roles.can_manage_role?/2` — pass `actor:` to every role-changing function
- The first Owner is created through `PhoenixKit.Users.Setup` — public sign-up
  never makes the first Owner without proof (`config :phoenix_kit, first_owner:`
  controls this; `:auto` is the default, `:open` restores the old
  first-registrant-becomes-Owner behaviour). The console way is
  `mix phoenix_kit.create_owner`.

### Permissions
- Allowlist model: row present = granted, absent = denied; Owner always has full access
- Module keys gate admin sections; custom keys via `Permissions.register_custom_key/2`
- `"*"` superadmin key is a blanket Owner-equivalent grant
- Sub-permissions: dotted keys under a base (`"calendar.view_others"`)
- Admin-area gate: `Scope.can_access_admin_area?/1`
- Authorization decisions read through `Permissions.fetch_permissions_for_role/1`
  and fail closed on `{:error, _}`

## Component-Based Helpers (CRITICAL RULE)

### ❌ NEVER Use Private Helper Functions in Templates

**Problem**: Elixir compiler cannot see function calls made from HEEX templates, resulting in false "unused function" warnings.

```elixir
# ❌ WRONG - Creates compiler warnings
defmodule MyLive do
  defp format_date(date), do: Calendar.strftime(date, "%Y-%m-%d")
end

# Template: {format_date(user.created_at)}  ← Compiler doesn't see this
```

### ✅ ALWAYS Use Phoenix Components

**Solution**: Create reusable Phoenix Components that compiler can track.

```elixir
# ✅ CORRECT - Compiler sees component usage
defmodule PhoenixKitWeb.Components.Core.TimeDisplay do
  use Phoenix.Component

  attr :date, :any, required: true
  def formatted_date(assigns) do
    ~H"""<span>{Calendar.strftime(@date, "%Y-%m-%d")}</span>"""
  end
end

# Template: <.formatted_date date={user.created_at} />  ← Compiler tracks this
```

### How to Add New Helper Components

1. **Create component file**: `lib/phoenix_kit_web/components/core/[category].ex`
2. **Add import**: Edit `lib/phoenix_kit_web.ex` → `core_components()` function
3. **Use in templates**: `<.component_name attr={value} />`

**Existing component categories** (104 files in `lib/phoenix_kit_web/components/core/`):
- `badge.ex` - Role/status badges (`<.role_badge />`, `<.user_status_badge />`)
- `time_display.ex` - Time formatting (`<.time_ago />`, `<.expiration_date />`)
- `user_info.ex` - User data (`<.primary_role />`, `<.users_count />`)
- Form components: `button.ex`, `input.ex`, `select.ex`, `checkbox.ex`, `textarea.ex`
- Table toolkit: `table_default.ex`, `table_row_menu.ex`, `bulk_select.ex`, `pagination.ex`, `sortable.ex`
- Overlays: `modal.ex`, `resizable_modal.ex`, `confirm_button.ex`, `popover_panel.ex`, `context_menu.ex`
- Charts: `chart.ex`, `chart_lanes.ex`, `stat_card.ex`, `hero_stat_card.ex`

### Component Best Practices

1. ✅ **Group related helpers** - One category per file (time, currency, badges)
2. ✅ **Document with `@doc`** - Include examples and attribute descriptions
3. ✅ **Use `attr` validation** - Specify `:required`, `:default`, `:values`
4. ✅ **Private helpers OK** - Use `defp` INSIDE components for internal logic
5. ✅ **Semantic naming** - `<.time_ago />` not `<.fmt_t />`

### Why This Matters

- ✅ **Zero compiler warnings** - All component usage is tracked
- ✅ **Type safety** - Attributes validated at compile time
- ✅ **Reusability** - Use same component across all LiveViews

## UI/UX Best Practices

### Confirmation Dialogs

**Use the kit's built-in confirmation patterns — never the browser's `confirm()`.**

- A plain **`data-confirm="Are you sure?"`** on any element already asks in
  the kit's dialog (handled by `phoenix_kit.js`). `confirm_attrs/2` adds its
  words. This works in all browsers, including Safari.
- A **reversible destructive action in a dense row** is the two-step
  `<.confirm_button>` (`Core.ConfirmButton`).
- Dialog and form footers put **Cancel (ghost) left** and the **confirm
  rightmost**; a destructive confirm is red with a specific verb.
- ⋮ menus end with the destructive item after a divider.

```heex
@-- Simple: data-confirm asks in the kit's dialog --
<button phx-click="delete_item" data-confirm="Are you sure?">Delete</button>

@-- Two-step for dense rows --
<.confirm_button
  phx-click="delete_item"
  phx-value-id={item.id}
  confirm_text="Delete this item?"
>
  Delete
</.confirm_button>
```

**Never build a hand-rolled confirmation modal** — it drifts from the kit's
dialog on translations, dark themes, focus trapping and accessibility.

### Forms

- **Every `<form phx-change=…>` needs a unique `id`** — without it LiveView
  form recovery is silently disabled. LiveComponent → derive from `@id`;
  inside a comprehension → include the row uuid.
- A `disabled` `<.checkbox>` still submits its **un-disabled** hidden
  `value="false"` fallback. Don't use `disabled` to mean "inactive right now"
  in a settings form.

### Protected Routes
- Wrap protected LiveView routes in `live_session` with appropriate `on_mount` hooks
- Use scope-based authentication for fine-grained access control

### Content Security Policy

- Every inline `<script>` and `<style>` carries the host's nonce:
  `nonce={PhoenixKitWeb.CSP.nonce(:script)}` in HEEx.
- **No inline event handlers** (`onclick=`, `onerror=` …). Use `data-pk-*`
  attributes (handled by one document listener in `phoenix_kit.js`) or
  `phx-` bindings.
- A `<style>` or `<script>` the bundles create is stamped with
  `PhoenixKitInternals.adoptStyle(el)` before inserting it.

## Installation
PhoenixKit uses Igniter for semi-automatic installation, handling migration generation, configuration, and router integration automatically.

- `mix phoenix_kit.install` — install
- `mix phoenix_kit.update` — update
- `mix phoenix_kit.status` — installation status
- `mix phoenix_kit.doctor` — diagnose common issues

## Architecture
- Library-first design (not an OTP application)
- PostgreSQL-only for production optimization
- Versioned schema migrations with forward compatibility (Oban-style, in `lib/phoenix_kit/migrations/postgres/`)
- Minimal dependencies, uses your existing infrastructure
- Feature modules live in standalone `phoenix_kit_*` Hex packages; core provides the foundation (auth, roles, settings, admin chrome, components, API)
