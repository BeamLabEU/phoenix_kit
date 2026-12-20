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

  Guide: `dev_docs/guides/2026-12-11-offline-foundation.md`; design:
  `dev_docs/plans/2026-12-11-offline-foundation.md`. The two config keys are
  independent of each other; the setting, once saved, sets both.
  """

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
  Where core serves Etcher's offline service worker.

  The same on every page, whatever the language: a site has one worker, and
  registering it under a second URL replaces the first registration.
  """
  @spec worker_url() :: String.t()
  def worker_url, do: Routes.path("/assets/etcher-offline-sw.js", locale: :none)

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
  written to the outbox (`used_cookie/0` came with the request), answers
  with `wipe_cookie/0`, so the next page that loads `phoenix_kit.js` deletes
  the outbox database, and drops `used_cookie/0`. Otherwise the conn is
  returned untouched: a site that never used the outbox sends no new cookie.

  Runs whatever `available?/0` says, so turning offline mode off later still
  wipes what was stored while it was on.
  """
  @spec after_logout(Plug.Conn.t()) :: Plug.Conn.t()
  def after_logout(%Plug.Conn{} = conn) do
    conn = fetch_cookies(conn)

    if Map.has_key?(conn.req_cookies, @used_cookie) do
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

  defp raw_config do
    case Application.get_env(:phoenix_kit, :offline, []) do
      list when is_list(list) -> if Keyword.keyword?(list), do: list, else: []
      _ -> []
    end
  end
end
