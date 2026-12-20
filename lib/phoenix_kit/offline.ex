defmodule PhoenixKit.Offline do
  @moduledoc """
  Working with no connection.

  ## The switch

  One site setting turns offline mode on and off: **Settings → General →
  Features → Offline mode** (`setting_key/0`, `mode_enabled?/0`). Off by
  default: not every site needs it, and it keeps data on people's devices.
  It turns on both parts below together.

  A second setting says who gets it (`roles_setting_key/0`,
  `allowed_roles/0`): everyone (the default), or only people acting in one
  of the chosen roles. Roles are matched by name (a role's
  `name` is a fixed key) against the person's scope (`Scope.user_roles/1`,
  so a role switcher session counts only the role being acted as). No role
  chosen means nobody (stored as `":none"`, because a settings form writes
  the default over an empty value): a blank list is never read as "all". A
  signed-out visitor (the marker's `anonymous`) is covered by "everyone"
  only.

  Code that serves one part to a person asks `enabled_for?/1` or
  `available_for?/1`; `enabled?/0` and `available?/0` are the site switch
  alone (the Etcher worker file is served on the site switch: it holds no
  data, and only a page that is offline for its viewer registers it).

  The config keys below are only the fallback for a site where nobody has
  saved the setting yet, so a host that turned a part on in `config.exs`
  keeps it after an upgrade. Once the setting is saved, it decides, whatever
  the config says. The outbox caps stay config-only.

  ## Offline annotating (Etcher)

  Annotating with no connection (Etcher's offline mode), for the media viewer
  and anything else that draws through Etcher (`phoenix_kit_boards`).

  Part of offline mode. Before the setting is saved, it follows

      config :phoenix_kit, offline_annotations: true

  On, a file annotated once online is kept on the device: a service worker
  (Etcher's `etcher-offline-sw.js`, served by core at `worker_url/0`) keeps
  the page and the files it loaded, every save is also kept in the browser,
  and opened with no connection the viewer starts from this device's copy.
  When the connection is back the page reloads and sends what was done,
  merged shape by shape with whatever changed on the server meanwhile. A
  shape with a comment thread is never deleted by an offline device.

  The worker answers only for the pages and files a viewer asked it to keep;
  everything else goes to the network untouched. It needs a secure page
  (https, or localhost). `enabled?/0` is this switch.

  ## The offline foundation (for modules)

  Generic groundwork a module can build its own offline support on, used by
  nothing in core yet. Part of offline mode. Before the setting is saved, it
  follows `enabled:` here; the caps always come from here:

      config :phoenix_kit, :offline,
        enabled: true,
        # caps of the browser outbox (defaults shown)
        max_entries: 500,          # per namespace, per person
        max_entry_bytes: 1_000_000, # one entry, as JSON (UTF-8 bytes)
        max_age_days: 30            # older entries are dropped when read

  `available?/0` is this switch. On, a page that renders
  `PhoenixKitWeb.Components.Core.OfflineMarker.offline_marker/1` can use the
  browser outbox `window.PhoenixKitOffline.store(namespace)` (IndexedDB,
  partitioned per signed-in person, wiped at logout through
  `after_logout/1`). The connection status (`data-pk-connection` on
  `<html>`) and the unsent-work guard (`data-pk-unsent-guard`) need no
  switch: they store nothing.

  ## Logging out

  What a device keeps for offline use is the signed-in person's, so a logout
  takes it all: the outbox, Etcher's offline copies (pages, pictures, shapes,
  photos waiting for upload) and every browser cache named `pk-…`. A click
  on a link to `/users/log-out` is held while `phoenix_kit.js` asks each of
  these sources (`window.PhoenixKitOffline.source/2`; a module registers its
  own); when changes made offline are not sent yet, the kit's dialog asks
  first (Cancel stays signed in). The page after a logout forgets
  everything once more (`after_logout/1`), for a logout that came another
  way.

  Guide: `dev_docs/guides/2026-12-11-offline-foundation.md`; design:
  `dev_docs/plans/2026-12-11-offline-foundation.md`. The two config keys are
  independent of each other; the setting, once saved, sets both.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Plug.Conn, only: [fetch_cookies: 1, put_resp_cookie: 4, delete_resp_cookie: 3]

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes

  @setting "offline_mode_enabled"
  @roles_setting "offline_mode_roles"
  @all_roles ":all"
  @no_roles ":none"

  @defaults [max_entries: 500, max_entry_bytes: 1_000_000, max_age_days: 30]

  # Set by `phoenix_kit.js` the first time the outbox writes (nothing secret:
  # it only says "this browser has an outbox"); answered at logout.
  @used_cookie "pk_offline_used"
  # Set at logout; the next page that loads `phoenix_kit.js` deletes the
  # outbox database and this cookie.
  @wipe_cookie "pk_offline_wipe"
  @wipe_max_age 30 * 24 * 3600

  @doc ~s|The site setting that turns offline mode on (`"true"` / `"false"`).|
  @spec setting_key() :: String.t()
  def setting_key, do: @setting

  @doc """
  The site setting that says who gets offline mode: `":all"` (everyone, the
  default), `":none"` (nobody) or role names, one per line.
  """
  @spec roles_setting_key() :: String.t()
  def roles_setting_key, do: @roles_setting

  @doc "The stored value of `roles_setting_key/0` that means everyone."
  @spec all_roles() :: String.t()
  def all_roles, do: @all_roles

  @doc "The stored value of `roles_setting_key/0` that means nobody."
  @spec no_roles() :: String.t()
  def no_roles, do: @no_roles

  @doc """
  The value to store for a list of role names: `no_roles/0` for none, else
  the names one per line. The two markers are never taken for role names.
  """
  @spec encode_roles([String.t()]) :: String.t()
  def encode_roles(names) when is_list(names) do
    names
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 in ["", @all_roles, @no_roles] or String.contains?(&1, ["\n", "\r"])))
    |> Enum.uniq()
    |> case do
      [] -> @no_roles
      kept -> Enum.join(kept, "\n")
    end
  end

  @doc """
  Who gets offline mode: `:all`, or the names of the roles that do (`[]` is
  nobody).
  """
  @spec allowed_roles() :: :all | [String.t()]
  def allowed_roles, do: parse_roles(Settings.get_setting_cached(@roles_setting, @all_roles))

  @doc """
  Reads a stored `roles_setting_key/0` value: `":all"` (or no value) is
  `:all`; `":none"`, a blank value and anything that is not a string are
  `[]` (nobody); anything else role names one per line.
  """
  @spec parse_roles(term()) :: :all | [String.t()]
  def parse_roles(nil), do: :all

  def parse_roles(value) when is_binary(value) do
    case String.trim(value) do
      @all_roles ->
        :all

      @no_roles ->
        []

      _ ->
        value
        |> String.split(["\r\n", "\n"])
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 in ["", @all_roles, @no_roles]))
        |> Enum.uniq()
    end
  end

  def parse_roles(_), do: []

  @doc """
  Whether offline mode's audience includes the person of `scope`, whatever
  the site switch says: everyone when `allowed_roles/0` is `:all` (a
  signed-out visitor too), else a signed-in person acting in one of the
  roles.
  """
  @spec allowed?(term()) :: boolean()
  def allowed?(scope) do
    case allowed_roles() do
      :all -> true
      [] -> false
      names -> Scope.authenticated?(scope) and Enum.any?(Scope.user_roles(scope), &(&1 in names))
    end
  end

  @doc """
  `allowed?/1` for a user struct, building the scope only when the answer
  depends on roles. The user must be the session's (as the token loader
  gives it), so the active role and an organization link are honoured.
  """
  @spec allowed_user?(term()) :: boolean()
  def allowed_user?(nil), do: false

  def allowed_user?(user) do
    case allowed_roles() do
      :all -> true
      [] -> false
      _names -> allowed?(Scope.for_user(user))
    end
  end

  @doc "Offline annotating (`enabled?/0`) for the person of `scope`."
  @spec enabled_for?(term()) :: boolean()
  def enabled_for?(scope), do: enabled?() and allowed?(scope)

  @doc "The browser outbox (`available?/0`) for the person of `scope`."
  @spec available_for?(term()) :: boolean()
  def available_for?(scope), do: available?() and allowed?(scope)

  @doc """
  Whether offline mode is on: the saved setting, or, before anyone saved it,
  whether the config turns on either part (`default_mode?/0`).

  This is what Settings → General shows. Code that serves one part asks
  `enabled?/0` or `available?/0`, which differ from this only while the
  setting is unsaved.
  """
  @spec mode_enabled?() :: boolean()
  def mode_enabled?, do: Settings.get_boolean_setting(@setting, default_mode?())

  @doc """
  What offline mode reads as before the setting is saved: on when the config
  turns on either part, off otherwise (the shipped default). The setting's
  default in `PhoenixKit.Settings.get_defaults/0`.
  """
  @spec default_mode?() :: boolean()
  def default_mode?, do: annotations_config?() or foundation_config?()

  @doc """
  Whether offline annotating (Etcher) is on for the site (who gets it:
  `enabled_for?/1`): the offline mode setting, or, before it is saved,
  `config :phoenix_kit, offline_annotations: true` (only a literal `true`).
  """
  @spec enabled?() :: boolean()
  def enabled?, do: Settings.get_boolean_setting(@setting, annotations_config?())

  @doc """
  Where core serves the site's offline service worker.

  The same on every page, whatever the language: a site has one worker, and
  registering it under a second URL replaces the first registration. The
  name is Etcher's, which registered it first; the file holds core's worker
  and Etcher's (`worker_script/0`).
  """
  @spec worker_url() :: String.t()
  def worker_url, do: Routes.path("/assets/etcher-offline-sw.js", locale: :none)

  @doc """
  Whether the offline service worker is served: while either switch is on
  (Etcher's offline annotating needs it, and so do the foundation's offline
  pages and downloads).
  """
  @spec worker_on?() :: boolean()
  def worker_on?, do: enabled?() or available?()

  @worker_path Path.expand("../../priv/static/assets/phoenix_kit_offline_sw.js", __DIR__)
  @external_resource @worker_path
  @worker_core File.read!(@worker_path)

  @doc """
  The service worker served at `worker_url/0`: core's part
  (`priv/static/assets/phoenix_kit_offline_sw.js`: who is signed in, kept
  pages, offline downloads), then Etcher's worker unchanged (it keeps a
  viewer's page and pictures), whose fetch listener leaves alone a request
  core's part answered. Core's listener is registered first, so it decides
  first.
  """
  @spec worker_script() :: String.t()
  def worker_script do
    prefix = Jason.encode!(Routes.url_prefix())

    """
    self.__PK_PREFIX__ = #{prefix};
    #{@worker_core}
    ;(function () {
      // Etcher's worker. Its fetch listener skips what core's part answered.
      var add = self.addEventListener;
      self.addEventListener = function (type, fn, opts) {
        var wrapped = type !== "fetch" ? fn : function (event) {
          if (event.__pkAnswered) return;
          return fn.call(this, event);
        };
        return add.call(self, type, wrapped, opts);
      };
      try {
        (function () {
    #{etcher_worker()}
        })();
      } finally {
        self.addEventListener = add;
      }
    })();
    """
  end

  # Called directly: the etcher floor always has it (see AssetsController).
  defp etcher_worker, do: Etcher.offline_worker()

  @doc """
  The header a kit page's response carries for the offline worker: the
  signed-in person's uuid, or `"anon"`. The worker takes the person from the
  last page the network answered and keeps copies only for them
  (`priv/static/assets/phoenix_kit_offline_sw.js`).
  """
  @spec identity_header() :: String.t()
  def identity_header, do: "x-pk-user"

  @doc """
  A public identifier for the host build, shared by the initial HTML and
  the worker's fresh response. Set `:build_id` under `:offline` to a string
  that changes with the deployment. Empty or absent disables the check.
  URL-safe Base64 keeps the same value valid in a header and in HTML.
  """
  @spec build_id() :: String.t() | nil
  def build_id do
    case Keyword.get(raw_config(), :build_id) do
      id when is_binary(id) and id != "" -> Base.url_encode64(id, padding: false)
      _ -> nil
    end
  end

  @doc """
  Stamps an HTML response with `identity_header/0` and, when configured,
  `x-pk-build` (`build_id/0`), while `worker_on?/0`.
  Run on every kit page (`PhoenixKitWeb.Integration`'s auto setup), after the
  current user is known.
  """
  @spec stamp_identity(Plug.Conn.t()) :: Plug.Conn.t()
  def stamp_identity(%Plug.Conn{} = conn) do
    if worker_on?() do
      Plug.Conn.register_before_send(conn, &put_identity/1)
    else
      conn
    end
  end

  defp put_identity(conn) do
    html? =
      conn
      |> Plug.Conn.get_resp_header("content-type")
      |> Enum.any?(&String.starts_with?(&1, "text/html"))

    if html? do
      who =
        case conn.assigns[:phoenix_kit_current_user] do
          %{uuid: uuid} when is_binary(uuid) -> uuid
          _ -> "anon"
        end

      conn = Plug.Conn.put_resp_header(conn, identity_header(), who)

      case build_id() do
        nil -> conn
        id -> Plug.Conn.put_resp_header(conn, "x-pk-build", id)
      end
    else
      conn
    end
  end

  @doc """
  Whether the offline foundation (the browser outbox) is on for the site (who
  gets it: `available_for?/1`): the offline mode setting, or, before it is
  saved, `config :phoenix_kit, :offline, enabled: true`. In the config only a
  literal `true` turns it on; any other shape (missing, not a keyword list)
  reads as off.

  A module asks `available_for?/1` before rendering anything offline-related
  for a person.
  """
  @spec available?() :: boolean()
  def available?, do: Settings.get_boolean_setting(@setting, foundation_config?())

  @doc """
  The outbox caps the browser applies, from the config with the defaults
  filled in. A value that is not a positive integer falls back to its
  default.

      iex> PhoenixKit.Offline.limits()
      %{max_entries: 500, max_entry_bytes: 1_000_000, max_age_days: 30}
  """
  @spec limits() :: %{
          max_entries: pos_integer(),
          max_entry_bytes: pos_integer(),
          max_age_days: pos_integer()
        }
  def limits do
    config = raw_config()

    Map.new(@defaults, fn {key, default} ->
      case Keyword.get(config, key) do
        n when is_integer(n) and n > 0 -> {key, n}
        _ -> {key, default}
      end
    end)
  end

  @doc """
  The name of the cookie `phoenix_kit.js` sets once the outbox has been
  written to.
  """
  @spec used_cookie() :: String.t()
  def used_cookie, do: @used_cookie

  @doc """
  The name of the cookie that tells the next page to wipe the outbox.
  """
  @spec wipe_cookie() :: String.t()
  def wipe_cookie, do: @wipe_cookie

  @doc """
  Called by every logout path (`PhoenixKitWeb.Users.Auth.log_out_user/1`,
  and the logout of one account of several). When this browser has ever
  written to the outbox (`used_cookie/0` came with the request), or offline
  annotating is on (`enabled?/0`: Etcher may keep copies on the device),
  answers with `wipe_cookie/0`, so the next page that loads `phoenix_kit.js`
  deletes the outbox database and forgets every offline copy, and drops
  `used_cookie/0`. Otherwise the conn is returned untouched: a site that
  keeps nothing offline sends no new cookie.

  Runs whatever `available?/0` says, so turning offline mode off later still
  wipes what was stored while it was on.
  """
  @spec after_logout(Plug.Conn.t()) :: Plug.Conn.t()
  def after_logout(%Plug.Conn{} = conn) do
    conn = fetch_cookies(conn)

    if Map.has_key?(conn.req_cookies, @used_cookie) or enabled?() do
      conn
      |> put_resp_cookie(@wipe_cookie, "1",
        path: "/",
        max_age: @wipe_max_age,
        http_only: false,
        same_site: "Lax",
        secure: conn.scheme == :https
      )
      |> delete_resp_cookie(@used_cookie, path: "/")
    else
      conn
    end
  end

  defp annotations_config?,
    do: Application.get_env(:phoenix_kit, :offline_annotations, false) == true

  defp foundation_config?, do: Keyword.get(raw_config(), :enabled, false) == true

  # The logout question `phoenix_kit.js` asks (`LOGOUT_WORDS` there, which a
  # test keeps equal to the .po files). Never called: it is where
  # `mix gettext.extract` finds them.
  @doc false
  def __logout_words__ do
    [
      gettext("Log out and delete unsent changes?"),
      gettext(
        "Changes made on this device and not sent yet: %{count}. Logging out deletes them. To keep them, cancel, go online and wait until they are sent.",
        count: 0
      ),
      gettext(
        "Changes made on this device may not be sent yet. Logging out deletes them. To keep them, cancel, go online and wait until they are sent."
      ),
      gettext("Log out and delete")
    ]
  end

  defp raw_config do
    case Application.get_env(:phoenix_kit, :offline, []) do
      list when is_list(list) -> if Keyword.keyword?(list), do: list, else: []
      _ -> []
    end
  end
end
