defmodule PhoenixKit.Users.LoginAlerts do
  @moduledoc """
  New-login security alerts ("we noticed a new login to your account").

  On every login (`PhoenixKitWeb.Users.Auth.log_in_user/3`), the request's
  `(network, user_agent_hash)` pair is checked against
  `PhoenixKit.Users.Auth.KnownDevice` rows for that user
  (`PhoenixKit.Utils.IpAddress.network/1`: IPv4 is the address, IPv6 is
  its `/64`). A row is persisted for every new pair either way (still used
  to enrich the self-service "Active Sessions" list with browser/OS/location
  per session — see `PhoenixKit.Users.Sessions.list_user_device_sessions/2`).
  The stored `ip_address` remains the full address (display, geo, audit).
  A `user.new_login_detected` activity entry is always logged too, for the
  audit trail.

  The reader-facing alarms — the email
  (`PhoenixKit.Users.Auth.UserNotifier.deliver_new_login_alert/2`) and the
  in-app notification — are narrower than "unrecognized pair", though. The
  new-device alarm (`new_login_alert_enabled`) is skipped when either:

    * this is the very first `KnownDevice` row the account has ever had
      (see below), or
    * the browser HAS been seen before for this account, regardless of IP
      (see "Recognizing a browser" below) — an IP alone changing is not "a
      new device" from the user's point of view. Most residential/mobile
      connections don't have a static IP, so alerting on IP change alone
      fires on a large fraction of logins from an already-trusted browser
      and trains people to ignore the email — the exact alert-fatigue
      failure this codebase already avoids elsewhere (see
      `PhoenixKit.Utils.SessionFingerprint`, which treats an IP-only
      mismatch as a mere warning, never an alarm).

  The first-device skip exists because registration ends by logging the new
  user in through this exact path (`log_in_user/3`), and an account with no
  device history yet cannot help but treat its own signup as "a new device" —
  without it, every signup on an installation with alerts on immediately
  received a "we noticed a new login" security email about the login it just
  performed to finish registering. The device is still recorded (so the
  *second* login, from anywhere else, correctly reads as new), and the
  activity entry still logs for the audit trail — only the two
  reader-facing alarms are suppressed.

  ## Recognizing a browser

  "Seen before" means either of two things:

    * **the device cookie** (`_phoenix_kit_device`): a random 256-bit value
      this module gives the browser at every sign-in and keeps for 400 days.
      The row stores `device_token_hash`, a SHA-256 of the account's uuid and
      that value, so the same browser reads differently for each account
      (no cross-account correlation from the table) and the raw value never
      reaches the database. It survives browser updates and IP changes, which
      the user-agent hash does not: the hash covers the whole user-agent
      string, version number included, so on its own every browser update
      would read as a new device and alert roughly once a month per browser.
      Someone else's browser never carries it.
    * **the same user-agent hash** as an earlier row, the only signal before
      the cookie existed. It keeps a browser from before V230, or one whose
      cookies were cleared, recognized until it updates; it never loosens
      anything compared to before the cookie.

  Matching on browser/OS family instead ("Chrome on Windows") would also fix
  updates, but it would silence an intruder who happens to use the most
  common browser and OS — the one case the alert is for. Not done on purpose.

  The cookie is unsigned on purpose: a forged value matches no row, and the
  check must not depend on `secret_key_base` being present on the conn.

  ## New country

  A second, independent alarm (`new_country_login_alert_enabled`), skipped
  on the account's first device like the other: the
  new device's country (`country_code`, resolved with its location) is one
  no earlier device of the account was seen in. It fires even when the
  browser is known — a familiar laptop signing in from abroad is the case it
  exists for. It stays quiet while the account has no known country at all
  (rows from before V230, or a lookup that never resolved): that sign-in
  records the baseline instead. A failed lookup never alerts. A VPN exit in
  another country does — there is no telling the two apart from here.

  The recording runs when either alarm is on, so each feeds the other's
  history.

  A recognized `(network, ua)` pair bumps `last_seen_at` without alerting.
  When country alerts are on, a row with no country gets another lookup at
  a sign-in, at most once a day per row and node (remembered in the
  `:login_country_lookups` cache, so an address that never resolves does
  not cost every sign-in a request). This lets existing devices establish a
  country baseline before the person travels. A country resolved this way
  for a row whose own lookup failed, and that the account was never seen
  in, alerts like any other new country, so a failed lookup cannot make one
  known in silence. A row from before V230 (no device cookie yet) is a
  device the account already had: its country is recorded without an alert.
  IPv4 still creates one row per address, because each address is its own network.

  The email is sent from a task of `PhoenixKit.TaskSupervisor`, not inside
  the sign-in request: a relay that stalls (gen_smtp waits up to 20 minutes
  for a reply) must not hold the person at the login form. It is not queued
  through Oban either: a "new device" login is rare per user, and the
  in-app notification and the activity entry are written before the request
  returns, so a node dying mid-send loses only the email. A send failure is
  logged and swallowed. `config :phoenix_kit, :login_alert_mail, :inline`
  sends in the calling process instead (the test suite sets it, so no task
  outlives a test holding a database connection).
  """

  import Ecto.Query

  require Logger

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.Render
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.KnownDevice
  alias PhoenixKit.Users.Auth.UserNotifier
  alias PhoenixKit.Utils.Geolocation
  alias PhoenixKit.Utils.IpAddress
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.SessionFingerprint
  alias PhoenixKit.Utils.UserAgent

  @device_cookie "_phoenix_kit_device"
  # 400 days: the longest a browser keeps a cookie (Chrome caps it there).
  @device_cookie_max_age 60 * 60 * 24 * 400
  @country_retry_cache :login_country_lookups

  @doc """
  Whether sign-ins are being recorded: either alarm is on.
  """
  @spec enabled?() :: boolean()
  def enabled?, do: device_alerts_enabled?() or country_alerts_enabled?()

  @doc """
  Whether a sign-in from a new device alerts (setting
  `new_login_alert_enabled`, default `false`).
  """
  @spec device_alerts_enabled?() :: boolean()
  def device_alerts_enabled?, do: Settings.get_boolean_setting("new_login_alert_enabled", false)

  @doc """
  Whether a sign-in from a new country alerts (setting
  `new_country_login_alert_enabled`, default `false`).
  """
  @spec country_alerts_enabled?() :: boolean()
  def country_alerts_enabled?,
    do: Settings.get_boolean_setting("new_country_login_alert_enabled", false)

  @doc """
  Records a login from `conn` for `user`, alerting on a new device or
  country, and returns `conn` with the device cookie set.

  No-ops entirely (no DB write, no email, no cookie) when both alarms are
  off. Never raises — a failure here must never block sign-in; the conn
  comes back unchanged.
  """
  @spec check(map(), Plug.Conn.t()) :: Plug.Conn.t()
  def check(user, conn) do
    if enabled?() do
      token = device_token(conn)
      do_check(user, conn, device_token_hash(user, token))
      put_device_cookie(conn, token)
    else
      conn
    end
  rescue
    error ->
      Logger.warning("[PhoenixKit.LoginAlerts] check failed: #{inspect(error)}")
      conn
  catch
    :exit, _reason ->
      Logger.warning("[PhoenixKit.LoginAlerts] check exited")
      conn
  end

  @doc """
  The name of the device cookie (see the moduledoc).
  """
  @spec device_cookie() :: String.t()
  def device_cookie, do: @device_cookie

  # The browser's device token, or a new one when it carries none (or junk).
  defp device_token(conn) do
    case Plug.Conn.fetch_cookies(conn).req_cookies[@device_cookie] do
      token when is_binary(token) ->
        if token =~ ~r/\A[A-Za-z0-9_-]{43}\z/, do: token, else: new_device_token()

      _ ->
        new_device_token()
    end
  end

  defp new_device_token,
    do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  defp device_token_hash(user, token) do
    :crypto.hash(:sha256, "#{user.uuid}:#{token}") |> Base.encode16(case: :lower)
  end

  # Refreshed at every sign-in, so a browser in use never loses it.
  defp put_device_cookie(conn, token) do
    Plug.Conn.put_resp_cookie(conn, @device_cookie, token,
      max_age: @device_cookie_max_age,
      same_site: "Lax",
      http_only: true,
      secure: true
    )
  end

  defp do_check(user, conn, device_hash) do
    fingerprint = SessionFingerprint.create_fingerprint(conn)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    repo = RepoHelper.repo()

    case matching_device(repo, user, fingerprint) do
      %KnownDevice{} = device ->
        refresh_device(repo, user, device, now, device_hash)

      nil ->
        # This (network, ua) pair is new, but the browser itself may not
        # be — an IP alone changing (a new DHCP lease, switching wifi to
        # mobile data, ...) or the browser updating itself is not "a new
        # device" worth alarming the user over. See the moduledoc. All three
        # facts are read BEFORE inserting the row below — once it's inserted
        # this account always has a matching device on file, and every
        # future check would wrongly read as "first device"/"new browser"/
        # "known country" too.
        ua = user_agent_header(conn)
        device = %{browser: UserAgent.browser(ua), os: UserAgent.os(ua)}
        new_browser? = not repo.exists?(same_browser_query(user, fingerprint, device_hash))

        first_device? =
          new_browser? and
            not repo.exists?(from(d in KnownDevice, where: d.user_uuid == ^user.uuid))

        %{location: location, country_code: country_code} = place_for(fingerprint.ip_address)
        new_country? = not first_device? and new_country?(repo, user, country_code)

        attrs =
          Map.merge(device, %{
            user_uuid: user.uuid,
            ip_address: fingerprint.ip_address,
            user_agent_hash: fingerprint.user_agent_hash,
            device_token_hash: device_hash,
            # Resolved once here and persisted (V147, V230) so the Active
            # Sessions list can show it and the next sign-in can compare
            # against it, without re-hitting the geo API.
            location: location,
            country_code: country_code,
            first_seen_at: now,
            last_seen_at: now
          })

        record_new_device(user, attrs, %{
          first_device?: first_device?,
          new_browser?: new_browser?,
          new_country?: new_country?
        })
    end
  end

  defp refresh_device(repo, user, device, now, device_hash) do
    place =
      if is_nil(device.country_code) and country_alerts_enabled?() and
           country_retry_due?(device) do
        place_for(device.ip_address)
      else
        %{location: nil, country_code: nil}
      end

    # Read before the country is written, as for a new row: afterwards this
    # account always knows the country. A row from before V230 is a device the
    # account already had, not a sign-in whose lookup failed: never an alarm.
    new_country? =
      not is_nil(device.device_token_hash) and new_country?(repo, user, place.country_code)

    # The row carries the cookie this browser holds NOW. A row matched by
    # network and browser whose cookie was since replaced (cleared once) used
    # to keep the first cookie's hash for good: the new one was stored
    # nowhere, so after the browser's next update neither the cookie nor the
    # user agent matched, and a device with a valid cookie got a "new device"
    # mail. A sign-in with no cookie keeps what the row has. The first
    # country stays as recorded: `record_country/3` writes it once.
    from(d in KnownDevice,
      where: d.uuid == ^device.uuid,
      update: [
        set: [
          last_seen_at: fragment("GREATEST(?, ?)", d.last_seen_at, ^now),
          device_token_hash: coalesce(type(^device_hash, :string), d.device_token_hash)
        ]
      ]
    )
    |> repo.update_all([])

    if place.country_code && record_country(repo, device, place) && new_country? do
      alert_late_country(user, device, place, now)
    end

    :ok
  end

  # At most one more lookup a day for a row with no country. The cache holds
  # the attempt, not `last_seen_at`: that moves at every sign-in, so someone
  # signing in daily would never be due. Without the cache (it fails open)
  # every sign-in of such a row looks up again.
  defp country_retry_due?(device) do
    if PhoenixKit.Cache.get(@country_retry_cache, device.uuid, false) do
      false
    else
      PhoenixKit.Cache.put(@country_retry_cache, device.uuid, true)
      true
    end
  end

  # One statement, so of two sign-ins that both resolved the country only one
  # records it (and alerts).
  defp record_country(repo, device, place) do
    {count, _} =
      from(d in KnownDevice, where: d.uuid == ^device.uuid and is_nil(d.country_code))
      |> repo.update_all(set: [country_code: place.country_code, location: place.location])

    count == 1
  end

  # A country that resolves late is still a country the account was never seen
  # in: without the alert, a sign-in whose lookup failed would make its country
  # a known one in silence at the next visit.
  defp alert_late_country(user, device, place, now) do
    attrs = %{
      ip_address: device.ip_address,
      browser: device.browser,
      os: device.os,
      location: place.location,
      country_code: place.country_code,
      first_seen_at: now
    }

    facts = %{first_device?: false, new_browser?: false, new_country?: true}
    notify(user, attrs, log_new_login(user, attrs, facts))
    deliver_alert(user, attrs)
  end

  # This browser, by its device cookie or by its exact user agent, at any IP.
  # See "Recognizing a browser" in the moduledoc.
  defp same_browser_query(user, fingerprint, device_hash) do
    from(d in KnownDevice,
      where:
        d.user_uuid == ^user.uuid and
          (d.device_token_hash == ^device_hash or
             d.user_agent_hash == ^fingerprint.user_agent_hash)
    )
  end

  # New only against a known history: an unresolved country never alerts, and
  # an account with no country on file yet (rows from before V230, lookups that
  # never resolved) takes this one as its baseline.
  defp new_country?(_repo, _user, nil), do: false

  defp new_country?(repo, user, country_code) do
    known =
      repo.all(
        from(d in KnownDevice,
          where: d.user_uuid == ^user.uuid and not is_nil(d.country_code),
          distinct: true,
          select: d.country_code
        )
      )

    known != [] and country_code not in known
  end

  # Unique index first. Scan same-UA rows by /64 only when grouping could
  # match a different stored address (IPv4 cannot).
  defp matching_device(repo, user, fingerprint) do
    exact =
      repo.get_by(KnownDevice,
        user_uuid: user.uuid,
        ip_address: fingerprint.ip_address,
        user_agent_hash: fingerprint.user_agent_hash
      )

    exact || network_device(repo, user, fingerprint)
  end

  defp network_device(repo, user, fingerprint) do
    network = IpAddress.network(fingerprint.ip_address)

    if network == fingerprint.ip_address do
      nil
    else
      repo.all(
        from(d in KnownDevice,
          where: d.user_uuid == ^user.uuid and d.user_agent_hash == ^fingerprint.user_agent_hash,
          order_by: [desc: d.last_seen_at]
        )
      )
      |> Enum.find(&(IpAddress.network(&1.ip_address) == network))
    end
  end

  defp record_new_device(user, attrs, facts) do
    repo = RepoHelper.repo()

    %KnownDevice{}
    |> KnownDevice.changeset(attrs)
    |> repo.insert(
      on_conflict: [set: [last_seen_at: attrs.last_seen_at]],
      conflict_target: [:user_uuid, :ip_address, :user_agent_hash]
    )

    entry = log_new_login(user, attrs, facts)

    # Reasons to stay quiet, all explained in the moduledoc: the account's
    # first-ever login (registration's own auto-login) is not a security
    # event, and an IP-only change or a browser update on an
    # already-recognized browser is not "a new device" either — unless it
    # comes from a new country and that alarm is on. Either way only the two
    # reader-facing alarms are skipped — the device row and activity entry
    # above still record it, so a genuinely new browser still reads as new.
    if alarm?(facts) do
      notify(user, attrs, entry)
      deliver_alert(user, attrs)
    end

    :ok
  end

  @doc false
  # Sends the new-login email without holding the caller: `{:ok, pid}` for
  # the task, `:ok` when sent inline (see the moduledoc), `:error` when no
  # task could be started.
  @spec deliver_alert(map(), map()) :: :ok | {:ok, pid()} | :error
  def deliver_alert(user, attrs) do
    run = fn -> safely_deliver(user, attrs) end

    if Application.get_env(:phoenix_kit, :login_alert_mail) == :inline do
      run.()
      :ok
    else
      started =
        case Process.whereis(PhoenixKit.TaskSupervisor) do
          nil -> Task.start(run)
          supervisor -> Task.Supervisor.start_child(supervisor, run)
        end

      case started do
        {:ok, pid} -> {:ok, pid}
        _failed -> :error
      end
    end
  catch
    :exit, _reason -> :error
  end

  defp safely_deliver(user, attrs) do
    UserNotifier.deliver_new_login_alert(user, attrs)
  rescue
    error ->
      Logger.warning("[LoginAlerts] new-login email raised #{inspect(error.__struct__)}")
      :error
  catch
    :exit, _reason ->
      Logger.warning("[LoginAlerts] new-login email exited")
      :error
  end

  defp alarm?(%{first_device?: true}), do: false

  defp alarm?(%{new_browser?: new_browser?, new_country?: new_country?}) do
    (new_browser? and device_alerts_enabled?()) or (new_country? and country_alerts_enabled?())
  end

  # The notice of the new sign-in: the inbox and the person's channels. The
  # `user.new_login_detected` activity is self-actor (actor == target), so the
  # activity→notification hook correctly skips it — this is the sanctioned
  # standalone path for an app-driven self-notice, filtered through the
  # recipient's "security" type preference (fail-open). `entry`, the logged
  # activity, lets it reach Telegram and the like with the inbox off. Not the
  # email channel: `deliver_alert/2` is this event's email. Links to the Sessions
  # tab, where the reader sees every signed-in device and can end the one that is
  # not theirs.
  defp notify(user, attrs, entry) do
    if Code.ensure_loaded?(Notifications) do
      Notifications.create(%{
        recipient_uuid: user.uuid,
        action: "user.new_login_detected",
        activity: entry,
        icon: "hero-shield-exclamation",
        link: Routes.user_settings_path(tab: "sessions"),
        text: Render.new_sign_in_text([attrs.browser, attrs.os, attrs.location])
      })
    end
  rescue
    error ->
      Logger.warning("[PhoenixKit.LoginAlerts] in-app notify failed: #{inspect(error)}")
      :ok
  end

  # The logged entry, or `nil` when it could not be logged.
  defp log_new_login(user, attrs, facts) do
    with true <- Code.ensure_loaded?(PhoenixKit.Activity),
         {:ok, entry} <- log_entry(user, attrs, facts) do
      entry
    else
      _ -> nil
    end
  rescue
    error ->
      Logger.warning("[PhoenixKit.LoginAlerts] activity log failed: #{inspect(error)}")
      nil
  end

  defp log_entry(user, attrs, facts) do
    PhoenixKit.Activity.log(%{
      action: "user.new_login_detected",
      module: "users",
      mode: "auto",
      actor_uuid: user.uuid,
      target_uuid: user.uuid,
      resource_type: "user",
      resource_uuid: user.uuid,
      metadata: %{
        "actor_role" => "user",
        "ip_address" => attrs.ip_address,
        "browser" => attrs.browser,
        "os" => attrs.os,
        "country_code" => attrs.country_code,
        "location" => attrs.location,
        "first_device" => facts.first_device?,
        "new_browser" => facts.new_browser?,
        "new_country" => facts.new_country?
      }
    })
  end

  defp user_agent_header(conn) do
    case Plug.Conn.get_req_header(conn, "user-agent") do
      [ua | _] -> ua
      [] -> nil
    end
  end

  @doc """
  Best-effort "City, Country" string for `ip_address`, or `nil`.

  Never raises; a lookup failure (disabled, rate-limited, invalid IP)
  just means the alert email omits the location line.
  """
  @spec location_for(String.t()) :: String.t() | nil
  def location_for(ip_address), do: place_for(ip_address).location

  @doc """
  Best-effort place for `ip_address`, from one lookup: `location` as in
  `location_for/1`, and `country_code`, the upper-case ISO 3166-1 alpha-2
  code (`nil` when the lookup failed or returned something else).

  Never raises.
  """
  @spec place_for(String.t()) :: %{location: String.t() | nil, country_code: String.t() | nil}
  def place_for(ip_address) do
    case Geolocation.lookup_location(ip_address) do
      {:ok, data} when is_map(data) ->
        %{location: location_text(data), country_code: country_code(data["country_code"])}

      _ ->
        %{location: nil, country_code: nil}
    end
  rescue
    _ -> %{location: nil, country_code: nil}
  catch
    :exit, _ -> %{location: nil, country_code: nil}
  end

  defp location_text(%{"city" => city, "country" => country})
       when is_binary(city) and city != "" and is_binary(country) and country != "",
       do: "#{city}, #{country}"

  defp location_text(%{"country" => country}) when is_binary(country) and country != "",
    do: country

  defp location_text(_), do: nil

  defp country_code(code) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()
    if code =~ ~r/\A[A-Z]{2}\z/, do: code
  end

  defp country_code(_), do: nil
end
