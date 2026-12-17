defmodule PhoenixKit.Offline do
  @moduledoc """
  Working with no connection. Two independent switches live here.

  ## Offline annotating (Etcher)

  Annotating with no connection (Etcher's offline mode), for the media viewer
  and anything else that draws through Etcher (`phoenix_kit_boards`).

  Off by default; a host turns it on with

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

  Generic groundwork a module can build its own offline support on. Off by
  default and used by nothing in core yet:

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
  `dev_docs/plans/2026-12-11-offline-foundation.md`. The two switches are
  independent: turning one on never turns on the other.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Plug.Conn, only: [fetch_cookies: 1, put_resp_cookie: 4, delete_resp_cookie: 3]

  alias PhoenixKit.Utils.Routes

  @defaults [max_entries: 500, max_entry_bytes: 1_000_000, max_age_days: 30]

  # Set by `phoenix_kit.js` the first time the outbox writes (nothing secret:
  # it only says "this browser has an outbox"); answered at logout.
  @used_cookie "pk_offline_used"
  # Set at logout; the next page that loads `phoenix_kit.js` deletes the
  # outbox database and this cookie.
  @wipe_cookie "pk_offline_wipe"
  @wipe_max_age 30 * 24 * 3600

  @doc """
  Whether offline annotating (Etcher) is on. Only a literal `true` turns it on.

  Unrelated to `available?/0`.
  """
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:phoenix_kit, :offline_annotations, false) == true

  @doc """
  Where core serves Etcher's offline service worker.

  The same on every page, whatever the language: a site has one worker, and
  registering it under a second URL replaces the first registration.
  """
  @spec worker_url() :: String.t()
  def worker_url, do: Routes.path("/assets/etcher-offline-sw.js", locale: :none)

  @doc """
  Whether the offline foundation is on (`config :phoenix_kit, :offline,
  enabled: true`). Only a literal `true` turns it on; any other shape of the
  config (missing, not a keyword list) reads as off.

  A module asks this before rendering anything offline-related. Unrelated to
  `enabled?/0` (Etcher's offline annotating).
  """
  @spec available?() :: boolean()
  def available?, do: Keyword.get(raw_config(), :enabled, false) == true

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

  Runs whatever `available?/0` says, so turning the foundation off later
  still wipes what was stored while it was on.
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
