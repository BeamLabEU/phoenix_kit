defmodule PhoenixKitWeb.Components.LayoutWrapperAdminHeaderTest do
  @moduledoc """
  The admin shell's header, for the visitor it was never written for.

  `/admin` is the landing page EVERY authenticated user can reach, so this
  chrome now renders for people who hold no permissions at all: no sidebar, no
  burger button, no page subtitle. The breadcrumb has to agree with the rest of
  it — telling someone with none of that that they are in the "Admin Panel" is
  the one claim left on the page that would be false.

  DB-free: both scopes are literal structs and every setting the layout reads is
  passed in as an assign.
  """
  use ExUnit.Case, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias PhoenixKit.Cache
  alias PhoenixKit.Test.LanguageSettings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Permissions
  alias PhoenixKitWeb.Components.LayoutWrapper

  defp scope(roles, permissions) do
    %Scope{
      user: %User{uuid: "0193a5e4-0000-7000-8000-0000000000d1", email: "head@example.com"},
      authenticated?: true,
      cached_roles: roles,
      cached_permissions: MapSet.new(permissions)
    }
  end

  defp plain_user_scope, do: scope(["User"], [])
  defp owner_scope, do: scope(["Owner"], Permissions.all_module_keys())

  defp admin_shell(scope, opts \\ []) do
    assigns = %{
      scope: scope,
      show_label: Keyword.get(opts, :show_admin_panel_label),
      show_descriptions: Keyword.get(opts, :show_page_descriptions),
      page_subtitle: Keyword.get(opts, :page_subtitle),
      dev_environment: Keyword.get(opts, :dev_environment),
      current_locale: Keyword.get(opts, :current_locale),
      socket: Keyword.get(opts, :socket)
    }

    ~H"""
    <LayoutWrapper.app_layout
      flash={%{}}
      socket={@socket}
      current_path="/admin"
      page_title="Dashboard"
      page_subtitle={@page_subtitle}
      project_title="Acme"
      show_admin_panel_label={@show_label}
      show_page_descriptions={@show_descriptions}
      dev_environment={@dev_environment}
      current_locale={@current_locale}
      phoenix_kit_current_scope={@scope}
    >
      <span id="pk-test-body">body</span>
    </LayoutWrapper.app_layout>
    """
    |> rendered_to_string()
  end

  test "an operator still sees the Admin Panel breadcrumb" do
    html = admin_shell(owner_scope())

    assert html =~ "Admin Panel"
    assert html =~ "Dashboard"
  end

  test "a visitor with no admin rights is not told they are in the Admin Panel" do
    html = admin_shell(plain_user_scope())

    refute html =~ "Admin Panel"
  end

  test "they still get a breadcrumb — the project title and the page" do
    # Omission, not a blank header: what remains is the ordinary
    # "project / page" trail the same markup already builds, so no new msgid
    # ships untranslated to do it.
    html = admin_shell(plain_user_scope())

    assert html =~ "Acme"
    assert html =~ "Dashboard"
  end

  test "page_crumbs render between the section and the title, linked when given a path" do
    assigns = %{scope: owner_scope()}

    html =
      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path="/admin"
        page_title="Copper"
        page_section="Catalogues"
        page_section_path="/admin/catalogue"
        page_crumbs={[
          %{label: "Plumbing", path: "/admin/catalogue/c1"},
          %{label: "Unlinked"}
        ]}
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <span id="pk-test-body">body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()

    assert html =~ ~s(href="/admin/catalogue/c1")
    assert html =~ "Plumbing"
    # A crumb without :path renders as plain text, not a link.
    assert html =~ "Unlinked"
    refute html =~ ~s(href="Unlinked")
    # The LAST crumb survives below sm (trail truncates from the left);
    # earlier crumbs collapse with the rest of the prefix.
    assert html =~ "items-center gap-1.5 min-w-0 flex"
    assert html =~ "hidden sm:flex max-w-48"
    refute html =~ "hidden sm:flex shrink-0"
    # Order: section before crumbs before title — checked inside the top
    # bar's breadcrumb (anchored past "Admin Panel"; the drawer markup
    # earlier in the document also mentions the page title).
    {admin_at, _} = :binary.match(html, "Admin Panel")
    header = binary_part(html, admin_at, byte_size(html) - admin_at)
    catalogues_at = :binary.match(header, "Catalogues") |> elem(0)
    plumbing_at = :binary.match(header, "Plumbing") |> elem(0)
    copper_at = :binary.match(header, "Copper") |> elem(0)
    assert catalogues_at < plumbing_at and plumbing_at < copper_at
  end

  # A page's own toolbar: `{Module, :fun}` rendered with the LiveView's
  # assigns — this is what a plugin LiveView (which cannot pass a slot
  # through `layouts/admin.html.heex`) uses for a status picker or its ⋮.
  defmodule ToolbarPage do
    use Phoenix.Component

    def header_toolbar(assigns) do
      ~H"""
      <form id="pk-test-status" phx-change="change_status">
        <select name="status"><option>{@status}</option></select>
      </form>
      <button id="pk-test-menu" phx-click="open_menu">⋮</button>
      """
    end
  end

  test "the :toolbar slot renders beside the title, before the action chip" do
    assigns = %{scope: owner_scope()}

    html =
      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path="/admin"
        page_title="Copper"
        page_action={%{icon: "hero-plus", label: "New", navigate: "/admin/new"}}
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <:toolbar><span id="pk-test-toolbar">tool</span></:toolbar>
        <span id="pk-test-body">body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()

    {admin_at, _} = :binary.match(html, "Admin Panel")
    header = binary_part(html, admin_at, byte_size(html) - admin_at)
    title_at = :binary.match(header, "Copper") |> elem(0)
    toolbar_at = :binary.match(header, "pk-test-toolbar") |> elem(0)
    action_at = :binary.match(header, ~s(href="/admin/new")) |> elem(0)
    assert title_at < toolbar_at and toolbar_at < action_at
    # The toolbar is rendered as given — the chip shell is the action's only.
    refute binary_part(header, toolbar_at - 120, 120) =~ "[&>*]:btn"
  end

  test "page_action is an icon-only circle unless show_label writes the label beside it" do
    assigns = %{scope: owner_scope()}

    render = fn action ->
      assigns = Map.put(assigns, :action, action)

      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path="/admin"
        page_title="Copper"
        page_action={@action}
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <span>body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()
    end

    link = fn html ->
      [tag] = Regex.run(~r{<a[^>]*href="/admin/new"[^>]*>.*?</a>}s, html)
      tag
    end

    circle = link.(render.(%{label: "New template", navigate: "/admin/new"}))
    assert circle =~ "btn-circle"
    refute circle =~ ">New template<"

    labelled = link.(render.(%{label: "New template", navigate: "/admin/new", show_label: true}))
    assert labelled =~ "max-sm:btn-circle"
    assert labelled =~ ~r{<span class="hidden sm:inline">\s*New template\s*</span>}
  end

  test "render_page_toolbar/1 renders {Module, :fun} with the page's assigns, nil without one" do
    rendered =
      LayoutWrapper.render_page_toolbar(%{
        page_toolbar: {ToolbarPage, :header_toolbar},
        status: "In progress",
        __changed__: nil
      })

    html = rendered_to_string(rendered)
    assert html =~ ~s(id="pk-test-status")
    assert html =~ ~s(phx-change="change_status")
    assert html =~ "In progress"
    assert html =~ ~s(phx-click="open_menu")

    assert LayoutWrapper.render_page_toolbar(%{page_title: "x"}) == nil
  end

  test "the REAL admin layout carries page_toolbar into the header (the plugin path)" do
    # `layouts/admin.html.heex` is the only thing a plugin LiveView can reach;
    # the module's fixture layout is a stand-in. Render the real one with a
    # LiveView-shaped assigns map, as Phoenix does, and find the toolbar in
    # the header — before the page body. The sweep, 2026-09-05.
    html =
      PhoenixKitWeb.Layouts.admin(%{
        socket: nil,
        flash: %{},
        inner_content: {:safe, ~s(<div id="pk-test-body">body</div>)},
        phoenix_kit_current_scope: owner_scope(),
        current_path: "/admin/projects/1",
        page_title: "Copper",
        project_title: "Acme",
        page_toolbar: {ToolbarPage, :header_toolbar},
        status: "In progress",
        __changed__: nil
      })
      |> rendered_to_string()

    toolbar_at = :binary.match(html, "pk-test-status") |> elem(0)
    body_at = :binary.match(html, "pk-test-body") |> elem(0)
    assert toolbar_at < body_at
    assert html =~ ~s(phx-change="change_status")
    assert html =~ ~s(phx-click="open_menu")
    assert html =~ "In progress"
  end

  test "a page_toolbar naming no function renders no toolbar rather than raising" do
    import ExUnit.CaptureLog

    log =
      capture_log(fn ->
        assert LayoutWrapper.render_page_toolbar(%{
                 page_toolbar: {ToolbarPage, :no_such_fun},
                 __changed__: nil
               }) == nil
      end)

    assert log =~ "no_such_fun/1 is not a function component"
  end

  test "a page_crumb with patch is a same-LiveView link, not a navigate" do
    assigns = %{scope: owner_scope()}

    html =
      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path="/admin"
        page_title="Pipes"
        page_section="Catalogues"
        page_section_path="/admin/catalogue"
        page_crumbs={[%{label: "Plumbing", patch: "/admin/catalogue/c1"}]}
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <span id="pk-test-body">body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()

    assert html =~ ~s(href="/admin/catalogue/c1")
    assert html =~ ~s(data-phx-link="patch")
    assert html =~ "Plumbing"
  end

  test "a crumb's switcher and the title's switcher render beside them" do
    assigns = %{scope: owner_scope()}

    html =
      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path="/admin"
        page_title="Pipes"
        page_section="Catalogues"
        page_section_path="/admin/catalogue"
        page_crumbs={[
          %{
            label: "Plumbing",
            path: "/admin/catalogue/c1",
            switcher: %{
              title: "Switch catalogue",
              items: [%{label: "Plumbing", navigate: "/admin/catalogue/c1", current: true}]
            }
          },
          %{label: "No switcher here", path: "/admin/catalogue/c2"}
        ]}
        page_title_switcher={
          %{
            title: "Switch category",
            items: [%{label: "Pipes", patch: "/admin/catalogue/c1?category=p", current: true}]
          }
        }
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <span id="pk-test-body">body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()

    # One switcher for the first crumb, none for the second, one for the title.
    assert html =~ ~s(id="pk-crumb-switcher-0")
    refute html =~ ~s(id="pk-crumb-switcher-1")
    assert html =~ ~s(id="pk-title-switcher")
    assert html =~ ~s(aria-label="Switch catalogue")
    assert html =~ ~s(aria-label="Switch category")
  end

  test "no switchers unless asked — the header renders as before" do
    html = admin_shell(owner_scope())
    refute html =~ "pk-crumb-switcher"
    refute html =~ "pk-title-switcher"
  end

  test "the breadcrumb tracks the same gate as the sidebar, not the page" do
    # `show_admin_nav` is one decision: no nav, no burger, no "Admin Panel".
    plain = admin_shell(plain_user_scope())

    refute plain =~ ~s(id="pk-admin-sidebar")
    refute plain =~ "Admin Panel"

    operator = admin_shell(owner_scope())

    assert operator =~ ~s(id="pk-admin-sidebar")
    assert operator =~ "Admin Panel"
  end

  describe "on phones the theme moves from the header into the account menu" do
    # Below `sm` the header's room goes to the breadcrumb trail. Desktop keeps
    # the header switcher; the menu entry is `sm:hidden`.
    test "the header switcher is hidden below sm" do
      doc = owner_scope() |> admin_shell() |> LazyHTML.from_fragment()

      [wrapper] =
        doc
        |> LazyHTML.query("div:has(> div[data-theme-dropdown] > details#admin-theme-dropdown)")
        |> LazyHTML.attribute("class")

      assert "max-sm:hidden" in String.split(wrapper)
    end

    test "the account menu carries a Theme entry, shown only below sm" do
      doc = owner_scope() |> admin_shell() |> LazyHTML.from_fragment()

      entry =
        LazyHTML.query(doc, "#pk-admin-account-menu > li:has(> details#pk-admin-menu-theme)")

      assert LazyHTML.attribute(entry, "class") == ["sm:hidden"]

      # The same choices as the header switcher.
      header =
        doc
        |> LazyHTML.query(~s(#admin-theme-dropdown button[data-phx-theme]))
        |> LazyHTML.attribute("data-phx-theme")

      menu =
        doc
        |> LazyHTML.query(~s(#pk-admin-menu-theme button[data-phx-theme]))
        |> LazyHTML.attribute("data-phx-theme")

      assert menu != []
      assert menu == header
    end
  end

  describe "the account menu's trigger" do
    # On phones it is the only way to Theme and Notifications. A focus-based
    # daisyUI dropdown: a tap focuses the trigger (a <div>, since Safari does
    # not focus a tapped <button>) and the menu shows; Enter or Space moves
    # into the menu (`data-pk-menu-button`, phoenix_kit.js).
    test "is a focusable button that Enter and Space open" do
      doc = owner_scope() |> admin_shell() |> LazyHTML.from_fragment()

      trigger =
        LazyHTML.query(doc, ".dropdown:has(> #pk-admin-account-menu) > [data-pk-menu-button]")

      assert LazyHTML.attribute(trigger, "role") == ["button"]
      assert LazyHTML.attribute(trigger, "tabindex") == ["0"]
      assert LazyHTML.attribute(trigger, "aria-haspopup") == ["menu"]
      assert LazyHTML.attribute(trigger, "aria-controls") == ["pk-admin-account-menu"]
    end
  end

  describe "the sidebar compact toggle" do
    # Compact mode is entirely client-side: `localStorage` + a `data-pk-sidebar`
    # stamp on <html>, with CSS doing the hiding. So what the server owes is
    # exactly the handles that machinery reads — and those are what is asserted
    # here, because a CSS selector that no longer matches anything fails
    # silently in a way no render test would otherwise catch.

    test "an operator gets the toggle" do
      html = admin_shell(owner_scope())

      assert html =~ "data-pk-sidebar-toggle"
      assert html =~ "pk-sidebar-toggle"
    end

    test "the pre-paint stamp ships above the sidebar markup" do
      # Order is the whole point: the script must run before the menu is
      # parsed, or a viewer who chose compact sees a frame of the full-width
      # sidebar on every load.
      html = admin_shell(owner_scope())

      stamp = :binary.match(html, "__pkSidebarCompact") |> elem(0)
      sidebar = :binary.match(html, ~s(id="pk-admin-sidebar")) |> elem(0)

      assert stamp < sidebar
    end

    test "the shell renders the handles the compact styles select on" do
      # Only the shell's own handles here — the Dashboard Registry is not
      # started in this DB-free run, so there are no tabs to carry the
      # per-item ones. Those live in TabItemTest, against a literal Tab.
      html = admin_shell(owner_scope())

      assert html =~ "pk-sidebar "
      assert html =~ "pk-sidebar-label"
      assert html =~ "pk-sidebar-toggle-icon"
    end

    test "labels are rendered, not omitted — CSS hides them" do
      # Compact mode has no server round-trip, so the label has to be in the
      # DOM for CSS to hide it. It is also what keeps the link's accessible
      # name intact while collapsed.
      html = admin_shell(owner_scope())

      assert html =~ "pk-sidebar-label"

      # And the server never stamps the state itself — that is the client's
      # job, pre-paint. Checked on the <html> OPEN TAG specifically: the
      # attribute name also appears throughout the stylesheet's selectors, so
      # a whole-document match would pass for the wrong reason.
      [open_tag | _] = String.split(html, ">", parts: 2)
      refute open_tag =~ "data-pk-sidebar"
    end

    test "a visitor with no admin rights gets neither sidebar nor toggle" do
      html = admin_shell(plain_user_scope())

      refute html =~ ~s(id="pk-admin-sidebar")
      refute html =~ "data-pk-sidebar-toggle"
    end
  end

  describe "compact-mode stylesheet" do
    # These guard a bug that shipped: the flyout's label overrides were written
    # without the `html[data-pk-sidebar="compact"]` prefix, read (1,2,0) against
    # the rail's own (1,2,1) hiding rule, and lost — so the flyout rendered as a
    # column of anonymous icons, which is the one thing it exists to prevent.
    # The `@media` block the rail rules live in contributes NO specificity, so
    # the prefix is the only thing separating them.

    defp compact_css do
      html = admin_shell(owner_scope())
      [_, rest] = String.split(html, "<style data-phoenix-kit-sidebar>", parts: 2)
      [css, _] = String.split(rest, "</style>", parts: 2)
      css
    end

    test "every flyout override outranks the rail rule it has to beat" do
      for line <- String.split(compact_css(), "\n"),
          String.contains?(line, ".pk-sidebar-flyout"),
          String.contains?(line, "{") do
        assert String.starts_with?(String.trim(line), ~s(html[data-pk-sidebar="compact"])),
               """
               Flyout override without the compact prefix — it will lose on \
               specificity to the rail rule and the flyout will show icons \
               with no text:

                 #{String.trim(line)}
               """
      end
    end

    test "the flyout un-hides the labels the rail hides" do
      css = compact_css()

      assert css =~ ".pk-sidebar-flyout .pk-sidebar-label"
      assert css =~ "clip-path: none"
    end

    test "the collapsed rail marks the section you are in" do
      # Expanded, the highlight sits on the active subtab; collapsed, that row
      # is hidden, so without this nothing is marked at all.
      assert compact_css() =~ ~s([data-pk-branch-active="true"])
    end

    test "the rail marks with an edge bar, not the expanded menu's filled block" do
      css = compact_css()

      # A solid primary slab is most of a 5rem row — it reads as a state
      # rather than a marker.
      assert css =~ ~s(> a[aria-current="page"]::after)
      assert css =~ ~s([data-pk-branch-active="true"] > a::after)
    end

    test "the bar is backed by a light tint, with a plain-transparent fallback" do
      css = compact_css()

      # `transparent` FIRST: it cancels the `bg-primary` utility and is what a
      # browser without `color-mix` keeps — the bar-only rendering, which is a
      # correct result rather than a broken one.
      transparent = :binary.match(css, "background-color: transparent") |> elem(0)
      tint = :binary.match(css, "color-mix(in oklab, var(--color-primary) 12%") |> elem(0)

      assert transparent < tint
    end

    test "the tint is primary-based, so it stays distinct from hover" do
      # daisyUI hovers rows with `base-200`; a neutral tint at this weight
      # would be indistinguishable, and the row would stop saying which page
      # you are on the moment the pointer crossed it.
      css = compact_css()

      refute css =~ "background-color: var(--color-base-200)"
      assert css =~ ~s(> a[aria-current="page"]:hover)
    end

    test "the edge bar never reaches inside the flyout" do
      # `.tab-with-subtabs > a` is a direct-child combinator on purpose: the
      # flyout's links are descendants of the same sidebar, and there the
      # ordinary filled highlight is the right thing.
      # Selector lines only — `[aria-current` with the bracket, which the
      # prose in the comment above the rule does not have.
      for line <- String.split(compact_css(), "\n"),
          String.contains?(line, "[aria-current"),
          String.contains?(line, "#pk-admin-sidebar") do
        assert String.contains?(line, ".tab-with-subtabs > a")
      end
    end
  end

  describe "the show_admin_panel_label setting" do
    # An operator switch, deliberately show/hide rather than a title field: the
    # WORDING stays `gettext("Admin Panel")`, which ships translated in every
    # locale. A stored string would serve one operator's language to everyone.

    test "an operator keeps the label by default" do
      # `nil` means "read the setting", and with no row (and no database in
      # this run) `get_boolean_setting/2` answers with its `true` default —
      # so every existing install is unchanged.
      assert admin_shell(owner_scope()) =~ "Admin Panel"
    end

    test "turning it off drops the label" do
      html = admin_shell(owner_scope(), show_admin_panel_label: false)

      refute html =~ "Admin Panel"
    end

    test "turning it off leaves the rest of the breadcrumb intact" do
      # Hiding the chip must not cost the trail around it — the project name
      # and the page title are what the header is actually for.
      html = admin_shell(owner_scope(), show_admin_panel_label: false)

      assert html =~ "Acme"
      assert html =~ "Dashboard"
    end

    test "it does not touch the sidebar" do
      # Distinct from `show_admin_nav`, which is a PERMISSION verdict. An
      # operator who hides the chip is still an operator.
      html = admin_shell(owner_scope(), show_admin_panel_label: false)

      assert html =~ ~s(id="pk-admin-sidebar")
    end

    test "turning it on cannot show it to a visitor with no admin rights" do
      # The permission gate wins over the preference. Telling someone with no
      # sidebar and no operator content that they are in the "Admin Panel" is
      # the one claim on the page that would be false, setting or not.
      html = admin_shell(plain_user_scope(), show_admin_panel_label: true)

      refute html =~ "Admin Panel"
    end
  end

  describe "the [dev] tag beside the project title" do
    # Automatic — not a setting to remember to flip. `dev_environment: nil`
    # (the default) reads `WebsiteAccess.environment().looks_like_dev?`,
    # which is true under `mix test` (MIX_ENV=test is not "prod"). The
    # explicit-override tests below pin the behavior without depending on
    # that env fact.

    test "shows up under an explicit dev override" do
      html = admin_shell(owner_scope(), dev_environment: true)

      assert html =~ "[dev]"
    end

    test "an explicit false hides it even though `mix test` looks like dev" do
      html = admin_shell(owner_scope(), dev_environment: false)

      refute html =~ "[dev]"
    end

    test "defaults to the live heuristic — MIX_ENV=test is not \"prod\"" do
      html = admin_shell(owner_scope())

      assert html =~ "[dev]"
    end

    test "renders for a visitor with no admin rights too — it's project metadata, not a permission" do
      html = admin_shell(plain_user_scope(), dev_environment: true)

      assert html =~ "[dev]"
    end
  end

  describe "project title link — locale-aware, probed against the host's own router (issue #843)" do
    # A multilingual site: with the switch off no locale segment exists at all.
    setup do
      LanguageSettings.multilingual!()
    end

    # Both `.link` instances (the full title and the collapsed "…" variant,
    # which only renders once `page_title` is set — `admin_shell/2` always
    # passes one) used to hardcode `href="/"`, losing the locale a visitor on
    # e.g. `/ru/admin/...` was browsing in.
    #
    # The fix is NOT `Routes.locale_aware_path/2` (which every other admin
    # chrome link uses): that builds a path from a CANONICAL one via `path/2`,
    # which always adds `url_prefix` — under `url_prefix: "/phoenix_kit"`
    # (this suite's config) it would link the header to `/phoenix_kit/ru`,
    # core's OWN mount point, not the host's home page. `Routes.home_path/2`
    # is the fix instead: it targets the HOST's own root (`/ru`, never
    # `/phoenix_kit/ru`) and only where the host's router actually proves it —
    # `#685`'s invariant that a link is never handed out unprobed. Falls back
    # to the bare `/` — the same destination the old hardcoded `href="/"`
    # always produced — wherever the host has not declared a `/:locale` scope.
    #
    # `admin_shell/2`'s default `socket: nil` cannot exercise either branch
    # (`Routes.routable?/2` fails closed with no router), so these tests pass
    # an explicit socket carrying a real, compiled test router — the same
    # `conn_for/socket_for` pattern `SafeDestinationTest` uses.
    defmodule FakeController do
      def init(opts), do: opts
      def call(conn, _opts), do: conn
    end

    # Stands in for a host that declared a `/:locale` landing — the setup
    # core's own release notes have been asking multilingual hosts for.
    defmodule LocaleHomeRouter do
      use Phoenix.Router

      get "/:locale",
          PhoenixKitWeb.Components.LayoutWrapperAdminHeaderTest.FakeController,
          :home
    end

    # Declares nothing at all — the common case, a host with no locale-aware
    # home route (or none at all).
    defmodule NoHomeRouter do
      use Phoenix.Router
    end

    defp socket_for(router) do
      %Phoenix.LiveView.Socket{router: router, host_uri: URI.parse("http://localhost")}
    end

    # A synthetic `%Phoenix.LiveView.Socket{}` carries none of the internal
    # state `Phoenix.Component.live_render/3` needs, so it can only stand in
    # for a real socket where nothing in the render tree actually calls
    # `live_render`. The header's notifications bell does exactly that
    # whenever a socket AND a `bell_user` are both present — and `owner_scope/0`
    # carries a real `%User{}`, which is `bell_user` by way of
    # `phoenix_kit_current_scope.user`. `user: nil` keeps the Owner
    # permissions these tests need while keeping `bell_user` nil, so the bell
    # branch (irrelevant here) is skipped regardless of the socket.
    defp owner_scope_no_bell_user do
      %Scope{
        user: nil,
        authenticated?: true,
        cached_roles: ["Owner"],
        cached_permissions: MapSet.new(Permissions.all_module_keys())
      }
    end

    # Both title variants (full and collapsed) render one root link each.
    defp count_href(html, path) do
      html |> String.split(~s(href="#{path}")) |> length() |> Kernel.-(1)
    end

    test "links to the host's own localized root when the host routes it" do
      html =
        admin_shell(owner_scope_no_bell_user(),
          current_locale: "ru",
          socket: socket_for(LocaleHomeRouter)
        )

      assert count_href(html, "/ru") == 2
      assert count_href(html, "/") == 0
    end

    test "the default language on a prefixless-primary site links to the bare root" do
      # Same primed-cache setup as `PhoenixKit.Utils.UserSettingsPathTest`:
      # the setting is read through the ETS cache, so prime it in-process
      # instead of touching the database.
      Cache.put(:settings, "default_language_no_prefix", "true")

      html =
        admin_shell(owner_scope_no_bell_user(),
          current_locale: "en",
          socket: socket_for(LocaleHomeRouter)
        )

      assert count_href(html, "/") == 2
      assert count_href(html, "/en") == 0
    end

    test "falls back to the bare root when the host does not route a locale segment" do
      html =
        admin_shell(owner_scope_no_bell_user(),
          current_locale: "ru",
          socket: socket_for(NoHomeRouter)
        )

      assert html =~ ~s(href="/")
      refute html =~ ~s(href="/ru")
    end

    test "never links into core's own mount point, whichever way the host routes" do
      for router <- [LocaleHomeRouter, NoHomeRouter] do
        html =
          admin_shell(owner_scope_no_bell_user(),
            current_locale: "ru",
            socket: socket_for(router)
          )

        refute html =~ ~s(href="/phoenix_kit/ru")
        refute html =~ ~s(href="/phoenix_kit")
      end
    end

    test "with no locale assign, falls back to the default locale, same probe" do
      # No `current_locale` passed — `locale_aware_home_path/2` still resolves
      # it through the default locale, same as every other locale-aware link.
      html = admin_shell(owner_scope_no_bell_user(), socket: socket_for(LocaleHomeRouter))

      assert html =~ ~s(href="/en")
      refute html =~ ~s(href="/phoenix_kit")
    end

    test "with no router at all, falls back to the bare root — no regression from before #843" do
      html = admin_shell(owner_scope(), current_locale: "ru")

      assert html =~ ~s(href="/")
      refute html =~ ~s(href="/ru")
    end
  end

  describe "the show_page_descriptions setting" do
    # A page's one-line description is a site-wide choice, off by default:
    # the trail and the title are what the header is for.

    test "a page_subtitle stays out of the header by default" do
      html = admin_shell(owner_scope(), page_subtitle: "Everything about the dashboard")

      refute html =~ "Everything about the dashboard"
      assert html =~ "Dashboard"
    end

    test "turning it on puts the description after the title" do
      html =
        admin_shell(owner_scope(),
          page_subtitle: "Everything about the dashboard",
          show_page_descriptions: true
        )

      assert html =~ "Everything about the dashboard"
    end
  end

  describe "the header on a phone (below sm)" do
    # Below `sm` the leading crumbs and the "…" step aside so the page title
    # can be read in full: the logo is the way up (to the parent crumb), and
    # the title takes a smaller font on up to two lines inside the fixed-height
    # bar. These tests pin the markup that CSS then acts on — nothing here can
    # see the rendered result.

    @logo_uuid "0193a5e4-0000-7000-8000-0000000000a1"

    defp with_logo(_context) do
      LanguageSettings.start_cache!()
      Cache.put(:settings, "auth_logo_file_uuid", @logo_uuid)
      on_exit(fn -> Cache.invalidate(:settings, "auth_logo_file_uuid") end)
      :ok
    end

    defp phone_header(opts \\ []) do
      assigns = %{
        title: Keyword.get(opts, :title, "Copper"),
        section: Keyword.get(opts, :section),
        section_path: Keyword.get(opts, :section_path),
        crumbs: Keyword.get(opts, :crumbs, []),
        title_switcher: Keyword.get(opts, :title_switcher),
        current_path: Keyword.get(opts, :current_path, "/admin"),
        scope: Keyword.get_lazy(opts, :scope, &owner_scope/0)
      }

      ~H"""
      <LayoutWrapper.app_layout
        flash={%{}}
        socket={nil}
        current_path={@current_path}
        page_title={@title}
        page_section={@section}
        page_section_path={@section_path}
        page_crumbs={@crumbs}
        page_title_switcher={@title_switcher}
        project_title="Acme"
        phoenix_kit_current_scope={@scope}
      >
        <span id="pk-test-body">body</span>
      </LayoutWrapper.app_layout>
      """
      |> rendered_to_string()
      |> Floki.parse_document!()
    end

    defp attr_of(doc, selector, name) do
      doc |> Floki.find(selector) |> Floki.attribute(name) |> List.first()
    end

    defp title_classes(doc), do: attr_of(doc, "#pk-header-title", "class")

    @crumbs [
      %{label: "Plumbing", path: "/admin/catalogue/c1"},
      %{label: "Unlinked"}
    ]

    test "the page title is small and wraps onto two lines on a phone, one truncated line from sm up" do
      classes = title_classes(phone_header())

      # Phone-only overrides, stacked on the unchanged desktop classes.
      for class <- ~w(max-sm:text-xs max-sm:leading-tight max-sm:whitespace-normal
                      max-sm:line-clamp-2 max-sm:break-words) do
        assert classes =~ class
      end

      # Desktop keeps its single truncated line.
      assert classes =~ "truncate"
      assert classes =~ "font-semibold"
      refute classes =~ ~r/(^|\s)(text-xs|line-clamp-2)(\s|$)/
    end

    test "the header bar keeps its fixed height — the title cannot make it grow" do
      doc = phone_header()
      [{"div", attrs, _}] = Floki.find(doc, "header > div")
      classes = attrs |> Map.new() |> Map.fetch!("class")

      assert classes =~ "h-16"
      refute classes =~ "min-h"
    end
  end

  describe "the header on a phone, with a logo" do
    setup :with_logo

    test "the \"…\" crumb is gone on a phone but stays for sm..lg, where the title link is hidden" do
      doc = phone_header()
      [ellipsis] = Floki.find(doc, "a[title=Acme]")

      class = ellipsis |> Floki.attribute("class") |> List.first()
      assert class =~ "max-sm:hidden"
      assert class =~ "lg:hidden"
      assert Floki.text(ellipsis) =~ "…"
    end

    test "the separator before the title goes with it on a phone" do
      doc = phone_header()
      classes = attr_of(doc, "#pk-header-crumbs > span:first-child", "class")

      assert classes =~ "max-sm:hidden"
    end

    test "a visitor with no admin drawer keeps the \"…\" home link and its separator on a phone" do
      doc = phone_header(scope: plain_user_scope())

      [ellipsis] = Floki.find(doc, "a[title=Acme]")
      refute ellipsis |> Floki.attribute("class") |> hd() =~ "max-sm:hidden"
      assert Floki.attribute(ellipsis, "href") == ["/"]

      refute attr_of(doc, "#pk-header-crumbs > span:first-child", "class") =~ "max-sm:hidden"
    end

    test "the logo link carries the parent's label as its title and name" do
      doc = phone_header(crumbs: [%{label: "Plumbing", path: "/admin/catalogue/c1"}])

      assert attr_of(doc, "#pk-header-logo-link", "title") == "Plumbing"
      assert attr_of(doc, "#pk-header-logo-link", "aria-label") == "Plumbing"
    end

    test "a path crumb is a navigate link on the logo" do
      doc = phone_header(crumbs: [%{label: "Plumbing", path: "/admin/catalogue/c1"}])

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/admin/catalogue/c1"
      assert attr_of(doc, "#pk-header-logo-link", "data-phx-link") == "redirect"
    end

    test "a crumb with both patch and path links to the patch" do
      doc =
        phone_header(
          crumbs: [%{label: "Plumbing", patch: "/admin/catalogue/p", path: "/admin/catalogue/n"}]
        )

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/admin/catalogue/p"
      assert attr_of(doc, "#pk-header-logo-link", "data-phx-link") == "patch"
    end

    test "a crumb that points at the page being viewed is skipped" do
      doc =
        phone_header(
          section: "Catalogues",
          section_path: "/admin/catalogue",
          crumbs: [
            %{label: "Plumbing", path: "/admin/catalogue/c1"},
            %{label: "Pipes", path: "/admin/catalogue/c1/pipes"}
          ],
          current_path: "/admin/catalogue/c1/pipes"
        )

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/admin/catalogue/c1"
      assert attr_of(doc, "#pk-header-logo-link", "aria-label") == "Plumbing"
    end

    test "the desktop logo stays a plain image, hidden on a phone only" do
      doc = phone_header()
      [img] = Floki.find(doc, "#pk-header-logo")

      assert Floki.attribute(img, "class") == [
               "max-sm:hidden h-8 w-8 object-contain rounded-lg"
             ]

      # Not wrapped in a link: its desktop behaviour is unchanged.
      assert Floki.find(doc, "a #pk-header-logo") == []
    end

    test "the phone logo is a link to the nearest linked crumb above the page" do
      doc =
        phone_header(section: "Catalogues", section_path: "/admin/catalogue", crumbs: @crumbs)

      [link] = Floki.find(doc, "#pk-header-logo-link")

      # "Unlinked" has no path, so the last crumb WITH a link wins.
      assert Floki.attribute(link, "href") == ["/admin/catalogue/c1"]
      assert Floki.attribute(link, "aria-label") == ["Plumbing"]
      assert Floki.attribute(link, "class") |> hd() =~ "sm:hidden"
      assert Floki.find(link, "img") != []
    end

    test "with only a section, the logo goes to the section" do
      doc = phone_header(section: "Catalogues", section_path: "/admin/catalogue")

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/admin/catalogue"
    end

    test "a patch crumb is a same-LiveView link on the logo too" do
      doc =
        phone_header(
          section: "Catalogues",
          section_path: "/admin/catalogue",
          crumbs: [%{label: "Plumbing", patch: "/admin/catalogue/c1"}]
        )

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/admin/catalogue/c1"
      assert attr_of(doc, "#pk-header-logo-link", "data-phx-link") == "patch"
    end

    test "with no parent the logo keeps the home target the other header links use" do
      for opts <- [[], [section: "Catalogues"], [crumbs: [%{label: "Unlinked"}]]] do
        doc = phone_header(opts)

        assert attr_of(doc, "#pk-header-logo-link", "href") == "/"
        assert attr_of(doc, "#pk-header-logo-link", "aria-label") == nil
      end
    end

    test "the parent crumb steps aside on a phone — the logo is the way up" do
      doc =
        phone_header(section: "Catalogues", section_path: "/admin/catalogue", crumbs: @crumbs)

      crumbs = Floki.find(doc, "#pk-header-crumbs > span.items-center")

      assert length(crumbs) == 3

      for crumb <- crumbs do
        assert Floki.attribute(crumb, "class") |> hd() =~ "hidden sm:flex"
      end
    end

    test "a last crumb that carries a switcher stays visible on a phone, so the switch is reachable" do
      crumbs = [
        %{
          label: "Plumbing",
          path: "/admin/catalogue/c1",
          switcher: %{
            title: "Switch catalogue",
            items: [%{label: "Plumbing", navigate: "/admin/catalogue/c1", current: true}]
          }
        }
      ]

      doc =
        phone_header(section: "Catalogues", section_path: "/admin/catalogue", crumbs: crumbs)

      [last] = Floki.find(doc, "#pk-header-crumbs > span.items-center:nth-of-type(3)")
      class = last |> Floki.attribute("class") |> hd()

      assert class =~ "flex"
      refute class =~ "hidden"
    end

    test "a page without a title has a logo link home and no crumbs" do
      doc = phone_header(title: nil)

      assert attr_of(doc, "#pk-header-logo-link", "href") == "/"
      assert Floki.find(doc, "#pk-header-crumbs") == []
    end
  end

  describe "the header on a phone, without a logo" do
    test "the header keeps its old phone behaviour: the \"…\" link home and the last crumb stay" do
      doc =
        phone_header(section: "Catalogues", section_path: "/admin/catalogue", crumbs: @crumbs)

      assert Floki.find(doc, "#pk-header-logo-link") == []
      assert Floki.find(doc, "#pk-header-logo") == []

      [ellipsis] = Floki.find(doc, "a[title=Acme]")
      class = ellipsis |> Floki.attribute("class") |> hd()
      assert class =~ "lg:hidden"
      refute class =~ "max-sm:hidden"

      # The separator's class carries no stray trailing space either.
      assert attr_of(doc, "#pk-header-crumbs > span:first-child", "class") ==
               "text-base-content/30 shrink-0"

      last = doc |> Floki.find("#pk-header-crumbs > span.items-center") |> List.last()
      assert last |> Floki.attribute("class") |> hd() =~ "flex"
      refute last |> Floki.attribute("class") |> hd() =~ "hidden"
    end
  end
end
