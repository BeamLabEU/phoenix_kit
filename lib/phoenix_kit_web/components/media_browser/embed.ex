defmodule PhoenixKitWeb.Components.MediaBrowser.Embed do
  alias PhoenixKit.Utils.Pagination

  @moduledoc """
  One-line embedder for `PhoenixKitWeb.Components.MediaBrowser`.

  LiveView uploads must live on the parent socket (not the LiveComponent),
  so embedding the MediaBrowser requires three small pieces of plumbing on
  the parent: an `allow_upload`, a `"validate"` event stub for the upload
  channel, and a `handle_info` delegator for component→parent messages.

  This module bundles all three into a single `use` call.

  ## Usage

      defmodule MyAppWeb.MediaPage do
        use MyAppWeb, :live_view
        use PhoenixKitWeb.Components.MediaBrowser.Embed

        def mount(_params, _session, socket) do
          {:ok, socket}
        end
      end

  Then in the template:

      <.live_component
        module={PhoenixKitWeb.Components.MediaBrowser}
        id="media-browser"
        parent_uploads={@uploads}
      />

  ## URL sync (shareable folder links)

  Pass `url_sync: true` (or `url_sync: [id: "your-component-id"]`) to make
  the embedded browser reflect the current folder / search / page / view
  in the page URL — so a deep link like `…?folder=<uuid>` reopens that
  folder on reload and can be shared with someone else.

      use PhoenixKitWeb.Components.MediaBrowser.Embed, url_sync: true

      # multiple browsers, or a non-default component id:
      use PhoenixKitWeb.Components.MediaBrowser.Embed,
        url_sync: [id: "my-media-browser"]

  With `url_sync` on, the host template must pass the controlled-mode
  attrs through to the component:

      <.live_component
        module={PhoenixKitWeb.Components.MediaBrowser}
        id="media-browser"
        on_navigate={:navigate}
        initial_params={@initial_params}
        parent_uploads={@uploads}
      />

  Everything else is automatic: `initial_params` is parsed from the URL
  in `on_mount`, folder navigation `push_patch`es the new params into the
  address bar, and a reload feeds them back to the component. The folder
  is tracked by **uuid** (stable across renames); an unknown / out-of-scope
  uuid falls back to root. The base path is taken from the live URL, so
  any router prefix is respected.

  URL sync is implemented with LiveView lifecycle hooks
  (`attach_hook(:handle_params)` + `attach_hook(:handle_info)` in
  `on_mount`), **not** injected `handle_params/3` clauses — so it composes
  cleanly with a host LiveView that already defines its own
  `handle_params` / `handle_info` (e.g. an `…/orders/:id/edit/files`
  page that loads the order in its own `handle_params`). Nothing to
  reconcile; both run. The `push_patch` only appends the query string to
  the *current* path, so every existing segment (locale, parent resource
  ids, sub-tab) is preserved.

  Single-browser-per-page is assumed: the query keys (`folder`, `q`,
  `page`, `per_page`, `orphaned`, `view`, `file`) are not namespaced per component, so two
  url-synced browsers on one page would fight over them. Give only one
  the `url_sync` option in that case. Any OTHER query param in the URL is
  the host's and is kept as it is when the browser navigates (the admin
  media page's `library`).

  ⚠ **`url_sync: true` makes the host LiveView un-embeddable.** It cannot
  itself be mounted with `live_render/3` afterwards. The `push_patch` this
  option performs reaches `sync_handle_params_with_live_redirect/5`, which
  invokes `view.handle_params/3` unconditionally — hence the stub injected
  below — and on an embedded mount `maybe_call_mount_handle_params/4` raises
  for any LiveView that exports `handle_params/3`, whatever its body does.
  The stub is therefore not a formality: it is what trades embeddability for
  a shareable URL. Hosts that must stay embeddable have to leave `url_sync`
  off.

  ## What gets injected

  * `on_mount` — calls `MediaBrowser.setup_uploads/1` so `@uploads.media_files`
    (and `@uploads.media_picker_files`, the upload a `picker` browser uses)
    is available on every mount of this LiveView. On connected mounts that
    also subscribes to storage file events and attaches a `:handle_info`
    hook forwarding `{:phoenix_kit_file_processed, uuid}` to every embedded
    browser — a just-uploaded file's thumbnails/dimensions appear live once
    background processing finishes, no reload needed. With `url_sync`, also
    assigns `:initial_params` parsed from the mount params.
  * Fallback `handle_event("validate", _, socket)` — absorbs the upload
    channel's `phx-change` events. User-defined clauses with other event
    names still win because they are defined first.
  * With `url_sync`: a `:handle_params` hook (feeds URL params to the
    component + captures the live path) and a `:handle_info` hook that
    intercepts `{MediaBrowser, id, {:navigate, _}}` and `push_patch`es,
    both attached in `on_mount` so they compose with the host's own
    handlers.
  * Fallback `handle_info({MediaBrowser, _, _}, socket)` — forwards to
    `MediaBrowser.handle_parent_info/2` for component registration and
    upload piping.
  * Fallback `handle_info({:leaf_changed, _}, socket)` and
    `handle_info({:leaf_suggest, _}, socket)` — route Leaf editor content
    updates and `@` / `#` typeahead requests from the sidebar comments (when
    PhoenixKitComments is installed) to
    `PhoenixKitComments.Web.CommentsComponent.forward_leaf_event/2`.
    Without this, comment Leaf editors render but the typed
    content never reaches the server. The clause only injects
    when `PhoenixKitComments.Web.CommentsComponent` is loaded —
    otherwise it's compiled away. User-defined `:leaf_changed`
    clauses (e.g. for a post-content editor on the same page)
    still win because they are defined first.

  All fallbacks are injected via `@before_compile`, so user clauses
  declared earlier in the module match before them.
  """

  alias PhoenixKitWeb.Components.MediaBrowser

  # ── on_mount ────────────────────────────────────────────────────
  # `:default` — uploads only (the no-url_sync path; unchanged).
  def on_mount(:default, _params, _session, socket) do
    {:cont, MediaBrowser.setup_uploads(socket)}
  end

  # `{:embed, %{...}}` — url_sync on: parse the URL params into
  # :initial_params so the component opens the shared folder on first render
  # (controlled mode reads @initial_params), and seed the nav baseline so the
  # :handle_params hook can skip redundant send_updates (see below). The
  # no-url_sync path uses `:default` above — `__using__` never emits
  # `{:embed, false}`, so there is no clause for it.
  def on_mount({:embed, %{id: component_id}}, params, _session, socket) do
    # `:initial_params` gives the component the right folder on the very
    # first (even static) render — avoids a flash of root before the
    # handle_params hook fires on connect. `:__phoenix_kit_mb_nav__` records
    # the params already reflected in the component so the hook can skip a
    # send_update when the next handle_params carries the same nav.
    nav = parse_nav_params(params)

    socket =
      socket
      |> MediaBrowser.setup_uploads()
      |> Phoenix.Component.assign(:initial_params, nav)
      |> Phoenix.Component.assign(:__phoenix_kit_mb_nav__, nav)
      |> attach_url_sync_hooks(component_id)

    {:cont, socket}
  end

  # URL-sync via lifecycle hooks rather than injected handle_params /
  # handle_info clauses, so it composes with a host LiveView that already
  # defines its own (e.g. an `…/orders/:id/edit/files` page that loads the
  # order in its own handle_params). The :handle_params hook feeds URL
  # params to the component and captures the live path; the :handle_info
  # hook intercepts the component's {:navigate, …} and push_patches the
  # new query onto that same path (preserving every path segment — locale,
  # parent resource ids, sub-tab), {:halt}ing so it doesn't fall through.
  #
  # The :handle_params hook fires on *every* navigation in the host LiveView,
  # not just media-browser ones, so it only send_updates when the parsed nav
  # actually changed — otherwise an unrelated host push_patch would make the
  # component re-run its folder/file/orphan/trash queries for no reason.
  defp attach_url_sync_hooks(socket, component_id) do
    socket
    |> Phoenix.LiveView.attach_hook(:phoenix_kit_mb_url_sync_params, :handle_params, fn
      params, uri, socket ->
        uri = URI.parse(uri)

        socket =
          socket
          |> Phoenix.Component.assign(:__phoenix_kit_mb_path__, uri.path)
          |> Phoenix.Component.assign(:__phoenix_kit_mb_extra_query__, foreign_query(uri.query))

        nav = parse_nav_params(params)

        if Phoenix.LiveView.connected?(socket) and nav != socket.assigns[:__phoenix_kit_mb_nav__] do
          Phoenix.LiveView.send_update(MediaBrowser, id: component_id, nav_params: nav)
          {:cont, Phoenix.Component.assign(socket, :__phoenix_kit_mb_nav__, nav)}
        else
          {:cont, socket}
        end
    end)
    |> Phoenix.LiveView.attach_hook(:phoenix_kit_mb_url_sync_info, :handle_info, fn
      {MediaBrowser, ^component_id, {:navigate, nav}}, socket ->
        # Most navigations (a folder, a page, the viewer) say nothing about the
        # toolbar: those keep what the URL has, so opening a folder does not
        # drop the filter. The toolbar's own changes name their key.
        nav = keep_view_options(nav, socket.assigns[:__phoenix_kit_mb_nav__])

        # The host's own query params (the admin media page's `library`)
        # ride along; the browser owns only its nav keys.
        qs =
          Map.merge(socket.assigns[:__phoenix_kit_mb_extra_query__] || %{}, build_nav_query(nav))

        base = socket.assigns[:__phoenix_kit_mb_path__] || "/"
        url = if qs == %{}, do: base, else: base <> "?" <> URI.encode_query(qs)
        {:halt, Phoenix.LiveView.push_patch(socket, to: url, replace: nav[:replace] == true)}

      _msg, socket ->
        {:cont, socket}
    end)
  end

  defp keep_view_options(nav, current) when is_map(current) do
    Enum.reduce([:type, :sort, :shape], nav, fn key, acc ->
      if Map.has_key?(acc, key), do: acc, else: Map.put(acc, key, current[key])
    end)
  end

  defp keep_view_options(nav, _current), do: nav

  @nav_keys ~w(folder q page per_page orphaned view file type sort shape edit)

  # The query params in the URL that are not the browser's own, kept across
  # its navigation so a host's params (a page-level filter, a tab) survive a
  # folder change.
  defp foreign_query(nil), do: %{}
  defp foreign_query(query), do: query |> URI.decode_query() |> Map.drop(@nav_keys)

  # ── Shared URL <-> nav-params helpers (public so a host with its own
  # handle_params can reuse the exact parse/build the macro uses) ──────

  @doc """
  Parse a LiveView params map into the `nav_params` shape MediaBrowser's
  controlled mode expects (`folder`, `q`, `page`, `per_page`,
  `filter_orphaned`, `view`, `file`, `type`, `sort`, `shape`).
  """
  def parse_nav_params(params) do
    %{
      folder: params["folder"],
      q: params["q"] || "",
      page: Pagination.parse_page(params["page"]),
      # The size at which the URL counted pages. With a fixed page size,
      # the browser translates the page number to keep its first file in view.
      per_page: params["per_page"],
      filter_orphaned: params["orphaned"] == "1",
      view: params["view"],
      # The file open in the modal viewer. In the URL so a refresh lands
      # back in the viewer on that file — not at root with the modal gone
      # and the user hunting for the folder and file again.
      file: params["file"],
      # `edit=1`: the viewer opens on the live drawing layer rather than the
      # burned copy. Only read, never written into a URL: a page that keeps
      # each picture's viewer for offline use (`MediaOffline`) asks for it,
      # since the switch to the live layer needs the server.
      edit: params["edit"] == "1",
      # The toolbar's view options. `nil` is the default of each.
      type: params["type"],
      sort: params["sort"],
      shape: params["shape"]
    }
  end

  @doc """
  Build the query-string map from a `{:navigate, params}` payload —
  omitting defaults so a root, unsearched, first-page view yields a clean
  bare URL.
  """
  def build_nav_query(p) do
    folder = p[:folder]
    q = p[:q] || ""
    page = p[:page] || 1
    filter_orphaned = p[:filter_orphaned] || false
    view = p[:view]
    file = p[:file]

    %{}
    |> then(&if(folder, do: Map.put(&1, "folder", folder), else: &1))
    |> then(&if(q != "", do: Map.put(&1, "q", q), else: &1))
    |> put_page(page, p[:per_page])
    |> then(&if(filter_orphaned, do: Map.put(&1, "orphaned", "1"), else: &1))
    |> then(&if(view == "all", do: Map.put(&1, "view", "all"), else: &1))
    |> then(&if(file, do: Map.put(&1, "file", file), else: &1))
    |> put_view_options(p)
  end

  # Page 1 starts at the first file whatever the size, so it needs neither key.
  defp put_page(query, page, per_page) when page > 1 do
    query = Map.put(query, "page", page)

    # A URL can carry `?per_page[a]=b`, which `URI.encode_query` raises on.
    if (is_integer(per_page) and per_page > 0) or (is_binary(per_page) and per_page != ""),
      do: Map.put(query, "per_page", per_page),
      else: query
  end

  defp put_page(query, _page, _per_page), do: query

  # The toolbar's type, sort and shape, each only when it is not its default.
  @view_option_defaults [type: "all", sort: "newest", shape: "all"]

  defp put_view_options(query, p) do
    Enum.reduce(@view_option_defaults, query, fn {key, default}, acc ->
      case p[key] do
        value when value in [nil, "", default] -> acc
        # A URL can carry `?type[a]=b`; `URI.encode_query` raises on a map.
        value when is_binary(value) -> Map.put(acc, Atom.to_string(key), value)
        _other -> acc
      end
    end)
  end

  defmacro __using__(opts) do
    sync =
      case Keyword.get(opts, :url_sync, false) do
        false -> false
        true -> %{id: "media-browser"}
        kw when is_list(kw) -> %{id: Keyword.get(kw, :id, "media-browser")}
      end

    on_mount_arg = if sync, do: {:embed, sync}, else: :default

    quote do
      @phoenix_kit_mb_url_sync unquote(sync != false)
      on_mount({PhoenixKitWeb.Components.MediaBrowser.Embed, unquote(Macro.escape(on_mount_arg))})
      @before_compile PhoenixKitWeb.Components.MediaBrowser.Embed
    end
  end

  defmacro __before_compile__(env) do
    # `url_sync` push_patches from the :handle_info hook. LiveView routes a
    # push_patch issued inside handle_info through
    # `sync_handle_params_with_live_redirect`, which calls
    # `call_handle_params!/4` with `exported?` defaulting to TRUE — i.e. it
    # invokes `view.handle_params/3` unconditionally. The :handle_params
    # hook already did the real work, but if the host LiveView defines no
    # handle_params/3 of its own that call blows up
    # (UndefinedFunctionError). Inject a trivial stub in exactly that case;
    # a host that defines its own keeps it (the hook composes alongside).
    stub_handle_params? =
      Module.get_attribute(env.module, :phoenix_kit_mb_url_sync, false) and
        not Module.defines?(env.module, {:handle_params, 3})

    handle_params_stub =
      if stub_handle_params? do
        quote do
          def handle_params(_params, _uri, socket), do: {:noreply, socket}
        end
      else
        quote do
        end
      end

    # Fully-qualified references on purpose: this code is injected into the
    # caller's module, where aliasing from Embed wouldn't be in scope.
    #
    # The leaf-forwarder is always injected (not gated at MACRO-compile
    # time on Code.ensure_loaded?) because phoenix_kit_comments may not be
    # loaded yet when phoenix_kit compiles — they're sibling deps with no
    # compile-order guarantee. Runtime `Code.ensure_loaded?` inside the
    # clause does the right thing: when the comments package is installed,
    # the event is forwarded; when it isn't, the clause is a no-op.
    quote do
      def handle_event("validate", _params, socket), do: {:noreply, socket}

      unquote(handle_params_stub)

      # credo:disable-for-next-line Credo.Check.Design.AliasUsage
      def handle_info(
            {PhoenixKitWeb.Components.MediaBrowser, _, _} = msg,
            socket
          ) do
        # credo:disable-for-next-line Credo.Check.Design.AliasUsage
        PhoenixKitWeb.Components.MediaBrowser.handle_parent_info(msg, socket)
      end

      def handle_info({:leaf_changed, _} = msg, socket) do
        # credo:disable-for-next-line Credo.Check.Design.AliasUsage
        PhoenixKitWeb.CommentsForwarding.forward_leaf_event(msg, socket)
      end

      # The comment composer's @ / # typeahead asks the host for matches.
      def handle_info({:leaf_suggest, _} = msg, socket) do
        # credo:disable-for-next-line Credo.Check.Design.AliasUsage
        PhoenixKitWeb.CommentsForwarding.forward_leaf_event(msg, socket)
      end

      # The embedded CommentsComponent (media viewer sidebar) reports
      # create/delete to the HOST process — LiveComponents can't receive
      # handle_info, so the message lands here. Without this clause,
      # deleting a comment killed the LV (FunctionClauseError → remount),
      # which read as "the page refreshed and the media modal closed".
      # File activity is additionally relayed to the browser so the open
      # viewer refreshes its tooltip counts and on-shape badges — the
      # component has already refreshed its own thread, but those live on
      # the canvas side.
      def handle_info({:comments_updated, %{resource_type: "file"} = payload}, socket) do
        # credo:disable-for-next-line Credo.Check.Design.AliasUsage
        PhoenixKitWeb.Components.MediaBrowser.notify_file_comments_changed(socket, payload)
      end

      def handle_info({:comments_updated, _}, socket), do: {:noreply, socket}
    end
  end
end
