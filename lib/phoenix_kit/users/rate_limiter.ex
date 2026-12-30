defmodule PhoenixKit.Users.RateLimiter.Backend do
  @moduledoc """
  Hammer 7.x backend for rate limiting.
  """
  use Hammer, backend: :ets
end

defmodule PhoenixKit.Users.RateLimiter do
  @moduledoc """
  Rate limiting for authentication endpoints to prevent brute-force attacks.

  This module provides comprehensive rate limiting protection for:
  - Login attempts (prevents password brute-forcing)
  - Magic link generation (prevents token enumeration)
  - Password reset requests (prevents mass reset attacks)
  - User registration (prevents spam account creation)

  ## Configuration

  Rate limits can be configured in your application config:

      # config/config.exs
      config :phoenix_kit, PhoenixKit.Users.RateLimiter,
        login_limit: 5,                    # Max login attempts per window
        login_window_ms: 60_000,           # 1 minute window
        magic_link_limit: 3,               # Max magic link requests per window
        magic_link_window_ms: 300_000,     # 5 minute window
        password_reset_limit: 3,           # Max password reset requests per window
        password_reset_window_ms: 300_000, # 5 minute window
        registration_limit: 3,             # Max registration attempts per window
        registration_window_ms: 3600_000,  # 1 hour window
        registration_ip_limit: 10,         # Max registrations per IP per window
        registration_ip_window_ms: 3600_000, # 1 hour window
        registration_global_limit: 300,    # public sign-up forms only; nil = off
        registration_global_window_ms: 3600_000,
        # The mail-sending endpoints (magic_link, password_reset,
        # confirmation_resend, and public registration) each take three
        # buckets: per address, per IP, and one site-wide cap on how many the
        # install will send at all.
        password_reset_ip_limit: 10,
        password_reset_ip_window_ms: 300_000,
        password_reset_global_limit: 100,      # nil switches the cap off
        password_reset_global_window_ms: 3600_000,
        # Referral code checks of visitors whose address is not known, all
        # together (a known address has its own bucket); nil = off.
        referral_validation_global_limit: 300,
        referral_validation_global_window_ms: 3600_000

  ## Security Features

  - **Login buckets count FAILURES only**: `check_login_rate_limit/2` takes a
    slot atomically BEFORE the password is verified, and
    `record_successful_login/2` hands it back. Taking it up front is what
    bounds a parallel burst — a read-then-count-later check lets every request
    in the burst see an empty bucket. Handing it back is what keeps ordinary
    sign-ins from locking an account out.
  - **Email-based rate limiting**: Prevents targeted attacks on specific accounts
  - **IP-based rate limiting**: Prevents distributed attacks from single sources
    (an IPv6 address counts by its `/64` — see `PhoenixKit.Utils.IpAddress.network/1`)
  - **Timing attack mitigation**: Consistent response times for valid/invalid emails
  - **Exponential backoff**: Automatically enforced through time windows
  - **Comprehensive logging**: All rate limit violations are logged for security monitoring

  ## Usage Examples

      # Check login rate limit
      case PhoenixKit.Users.RateLimiter.check_login_rate_limit(email, ip_address) do
        :ok -> proceed_with_login()
        {:error, :rate_limit_exceeded} -> show_rate_limit_error()
      end

      # Check magic link rate limit
      case PhoenixKit.Users.RateLimiter.check_magic_link_rate_limit(email) do
        :ok -> generate_magic_link()
        {:error, :rate_limit_exceeded} -> show_cooldown_message()
      end

  ## Production Recommendations

  - Use Redis backend for distributed systems (hammer_backend_redis)
  - Monitor rate limit violations for security threats
  - Adjust limits based on your application's usage patterns
  - Consider implementing CAPTCHA after multiple violations
  """

  require Logger

  alias PhoenixKit.Users.RateLimiter.Backend
  alias PhoenixKit.Utils.IpAddress

  # The lifetime of the handoff's source cookie, which the proof of a `start` is bound to.
  @handoff_proof_window_ms 60_000

  @default_config [
    # Login: 5 attempts per minute per email
    login_limit: 5,
    login_window_ms: 60_000,
    # Magic link: 3 requests per 5 minutes per email
    magic_link_limit: 3,
    magic_link_window_ms: 300_000,
    # Password reset: 3 requests per 5 minutes per email
    password_reset_limit: 3,
    password_reset_window_ms: 300_000,
    # Confirmation resend: 3 requests per 5 minutes per email
    confirmation_resend_limit: 3,
    confirmation_resend_window_ms: 300_000,
    # Per-IP companions for the three endpoints above. Each one SENDS MAIL on
    # an unauthenticated request, and an address bucket alone cannot see a
    # spray: ten thousand addresses, one hit each, no bucket ever fires.
    # Comfortably above what one person behind a shared NAT would ever need —
    # their own address bucket caps them at 3 — and far below what makes
    # mailbox flooding, sender-reputation damage or quota exhaustion worthwhile.
    magic_link_ip_limit: 10,
    magic_link_ip_window_ms: 300_000,
    password_reset_ip_limit: 10,
    password_reset_ip_window_ms: 300_000,
    confirmation_resend_ip_limit: 10,
    confirmation_resend_ip_window_ms: 300_000,
    # Site-wide backstop for the same three endpoints: the total number of these
    # emails the install will send in an hour, no matter who asks or from where.
    # The address and IP buckets both assume the attacker is concentrated; a
    # botnet with a fresh address and a fresh IP per request defeats both, and
    # only this one bounds the mail bill.
    #
    # Deliberately generous, because a site-wide cap is the one limit an
    # attacker can turn against everybody else: every request it refuses is a
    # real user who cannot reset their password. Treat it as a circuit breaker
    # sized so normal traffic never approaches it — if it trips, either the
    # install is under attack or the number is wrong, and both want an operator
    # looking. Set to `nil` to switch off.
    #
    # RAISE IT before anything that sends a crowd to the forgot-password form
    # at once — a forced credential rotation, a migration off another auth
    # provider. That is the one legitimate way to hit this, and hitting it
    # means the people you just told to reset their password cannot.
    #
    # Counts accepted REQUESTS, not delivered mail: a request for an address
    # that turns out not to exist still spends one. The IP bucket above is what
    # keeps that cheap to abuse — draining this costs an attacker a fresh IP
    # every ten tries. Per node, like every bucket here (see the Hammer/Redis
    # note in the moduledoc), so a multi-node install caps per node.
    magic_link_global_limit: 300,
    magic_link_global_window_ms: 3_600_000,
    password_reset_global_limit: 300,
    password_reset_global_window_ms: 3_600_000,
    confirmation_resend_global_limit: 300,
    confirmation_resend_global_window_ms: 3_600_000,
    # Registration: 3 attempts per hour per email
    registration_limit: 3,
    registration_window_ms: 3_600_000,
    # Registration IP: 10 attempts per hour per IP
    registration_ip_limit: 10,
    registration_ip_window_ms: 3_600_000,
    # Registration, site-wide: how many sign-ups the PUBLIC forms accept in an
    # hour, whoever asks. Each one sends mail to an address nobody has proven
    # (and the password form leaves a user row behind), so a botnet with a
    # fresh address and a fresh IP per request is bounded by this alone.
    #
    # Charged only when the caller says the request is an anonymous one
    # (`site_wide: true` — the kit's sign-up form and its magic-link request
    # do). `Auth.register_user/3` without it — fixtures, seeds, imports, OAuth,
    # the completion of a mailed link — never spends from it.
    #
    # The same warning as the caps above: an attacker who trips it stops real
    # sign-ups until the hour rolls. RAISE IT before a launch or a campaign
    # that sends a crowd to the sign-up form. `nil` switches it off.
    registration_global_limit: 300,
    registration_global_window_ms: 3_600_000,
    # QR login request creation: 10 per minute per IP (pre-auth, no email to key on)
    qr_login_limit: 10,
    qr_login_window_ms: 60_000,
    # Passkey sign-in answers: 10 per minute per IP (pre-auth, checked before any lookup)
    passkey_login_limit: 10,
    passkey_login_window_ms: 60_000,
    # Cross-domain handoff (`PhoenixKit.Handoff`). A handoff is counted once, where it starts:
    # 60 starts a minute per address leaves room for an office behind one NAT. The mint, which
    # reads the session and writes a row, counts per account (20 a minute) and per address (60 a
    # minute, as many as starts: a guest has no account to count). A redeem counts only when it
    # FAILS, 30 a minute per address (a wrong or replayed link, a guessing client).
    handoff_start_limit: 60,
    handoff_start_window_ms: 60_000,
    handoff_mint_limit: 20,
    handoff_mint_window_ms: 60_000,
    handoff_mint_ip_limit: 60,
    handoff_mint_ip_window_ms: 60_000,
    handoff_redeem_failure_limit: 30,
    handoff_redeem_failure_window_ms: 60_000,
    manager_invitation_limit: 10,
    manager_invitation_window_ms: 60_000,
    organization_enter_limit: 30,
    organization_enter_window_ms: 60_000,
    # File upload: 30 per minute per account. The endpoint requires auth, so an
    # account is always available to key on; this bounds storage/queue abuse by
    # an authenticated user without impeding a normal media-browser session.
    upload_limit: 30,
    upload_window_ms: 60_000,
    # Referral code validation: 20 per minute per IP. Pre-auth and IP-only —
    # there is no account to key on, and the point is to stop an anonymous
    # visitor searching the code space. Generous enough that a real person
    # correcting a typo never notices.
    referral_validation_limit: 20,
    referral_validation_window_ms: 60_000,
    # The same check when the visitor's address is not known: one bucket for all
    # such visitors, as many an hour as the public forms take sign-ups. It has to
    # leave room for everyone (20 a minute did not) and still bound a search of
    # the code space, which nothing else does: a wrong code is refused before the
    # registration limits. `nil` switches it off.
    referral_validation_global_limit: 300,
    referral_validation_global_window_ms: 3_600_000,
    # Invite-only code redemption: 10 per 10 minutes per ACCOUNT. Tighter than
    # validation because this screen is post-login, so a fresh account is a
    # fresh IP-keyed bucket — the account limit is the one that actually bounds
    # how much of the code space a determined attacker can sweep.
    referral_redemption_limit: 10,
    referral_redemption_window_ms: 600_000,
    # Access requests from redacted mentions: 10 per 10 minutes per ACCOUNT.
    # The partial unique index already stops repeat asks for the *same*
    # resource; this caps how many distinct invented uuids one client can
    # spam into the activity feed / admin queue.
    access_request_limit: 10,
    access_request_window_ms: 600_000,
    # "Check regions" on an Amazon SES connection form: 10 per 10 minutes per
    # ACCOUNT. One check is up to 65 requests to AWS from this server, and the
    # form's own cooldown is per page, so a reload would get around it.
    aws_region_check_limit: 10,
    aws_region_check_window_ms: 600_000
  ]

  @doc """
  Checks if login attempts are within rate limit.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}` if the limit is exceeded.

  This function implements dual rate limiting:
  - Per-email rate limiting (prevents targeted attacks on specific accounts)
  - Per-IP rate limiting (prevents distributed brute-force attacks)

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_login_rate_limit("user@example.com", "192.168.1.1")
      :ok

      # After 5 failed attempts:
      iex> PhoenixKit.Users.RateLimiter.check_login_rate_limit("user@example.com", "192.168.1.1")
      {:error, :rate_limit_exceeded}
  """
  def check_login_rate_limit(email, ip_address \\ nil) when is_binary(email) do
    email = normalize_email(email)
    config = get_config()

    limit = Keyword.get(config, :login_limit)
    window = Keyword.get(config, :login_window_ms)

    # HIT, never peek: the slot is taken atomically, before the password is
    # verified. A peek here with the count added only after the (slow) verify
    # let a parallel burst through whole — every request read an empty bucket.
    # A successful sign-in hands its slot back (`record_successful_login/2`),
    # so only failures stay counted.
    #
    # IP first: a request refused for its network must not also spend a slot
    # in the bucket of whatever address it named, or one blocked client could
    # lock out any account it likes.
    with :ok <- hit_login_ip(ip_address, window, limit) do
      case check_rate_limit("auth:login:email:#{email}", window, limit) do
        :ok ->
          :ok

        {:error, :rate_limit_exceeded} = error ->
          log_rate_limit_violation("login", "email:#{email}", limit, window)
          error
      end
    end
  end

  defp hit_login_ip(nil, _window, _limit), do: :ok

  defp hit_login_ip(ip_address, window, limit) do
    ip = IpAddress.network(ip_address)
    # Allow slightly higher limit for IP (to avoid false positives in shared networks)
    ip_limit = limit * 3

    case check_rate_limit("auth:login:ip:#{ip}", window, ip_limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("login", "ip:#{ip}", ip_limit, window)
        error
    end
  end

  @doc """
  Hands back the slot `check_login_rate_limit/2` took, after the password
  turned out to be correct.

  The check has to count the attempt before the outcome is known — that is
  what makes it atomic — so a success gives its slot back here. Without this,
  five ordinary sign-ins inside the window would lock the account out of the
  sixth.

  Call it on the success branch only, with the same arguments the check got.
  A correct password — even for a deactivated account — is not a brute-force
  attempt.
  """
  @spec record_successful_login(String.t(), String.t() | nil) :: :ok
  def record_successful_login(email, ip_address \\ nil) when is_binary(email) do
    window = Keyword.get(get_config(), :login_window_ms)

    release_slot("auth:login:email:#{normalize_email(email)}", window)
    if ip_address, do: release_slot("auth:login:ip:#{IpAddress.network(ip_address)}", window)

    :ok
  end

  # One atomic decrement with a floor of zero. Hammer's `inc/3` is specified
  # for positive increments only, so the counter is reached the way Hammer's
  # own fixed-window algorithm reaches it (`Hammer.ETS.update_counter/4`, the
  # `{key, window}` row of the backend's table). The floor matters: a check
  # made just before the window rolled would otherwise open the new window at
  # -1 and grant it an extra attempt.
  #
  # Never raises into a sign-in that just succeeded. If a Hammer upgrade moves
  # that layout the slot simply is not handed back — the old "successful
  # logins are counted" behaviour, which `rate_limiter_test.exs` fails on.
  defp release_slot(key, window) do
    now = Hammer.ETS.now()
    bucket = div(now, window)

    Hammer.ETS.update_counter(Backend, {key, bucket}, {2, -1, 0, 0}, (bucket + 1) * window)
    :ok
  rescue
    error ->
      Logger.warning("PhoenixKit.RateLimiter: could not release a login slot: #{inspect(error)}")
      :ok
  end

  @doc false
  @deprecated "check_login_rate_limit/2 now counts the attempt itself; call record_successful_login/2 on success instead"
  @spec record_failed_login(String.t(), String.t() | nil) :: :ok
  def record_failed_login(email, _ip_address \\ nil) when is_binary(email), do: :ok

  @doc """
  Checks whether file uploads are within rate limit, keyed on the uploading
  account. `POST /api/upload` requires authentication (see
  `PhoenixKitWeb.UploadController.resolve_upload_user/2`), so there is always an
  account to key on; this bounds storage-exhaustion and Oban-queue abuse by an
  authenticated user.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_upload_rate_limit(user_uuid)
      :ok
  """
  def check_upload_rate_limit(user_uuid) when is_binary(user_uuid) do
    config = get_config()

    key = "storage:upload:#{user_uuid}"
    limit = Keyword.get(config, :upload_limit)
    window = Keyword.get(config, :upload_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("upload", user_uuid, limit, window)
        error
    end
  end

  @doc """
  Checks if magic link generation is within rate limit.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}` if the limit is exceeded.

  Guarded by all three buckets — address, IP and site-wide. See
  `check_mail_endpoint/4` for why the order they are charged in matters.
  Pass the caller's IP whenever one is known; omitting it leaves only the
  address and site-wide buckets, which cannot see a spray.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_magic_link_rate_limit("user@example.com", "192.168.1.1")
      :ok

      # After 3 requests in 5 minutes:
      iex> PhoenixKit.Users.RateLimiter.check_magic_link_rate_limit("user@example.com", "192.168.1.1")
      {:error, :rate_limit_exceeded}
  """
  def check_magic_link_rate_limit(email, ip_address \\ nil) when is_binary(email) do
    check_mail_endpoint("magic_link", email, ip_address)
  end

  @doc """
  Checks if confirmation-email resends are within rate limit.

  The resend form is public and unauthenticated: each accepted request inserts
  a token and sends mail, so without a limit it is both a targeted mail-flood
  vector and — because only existing unconfirmed accounts do that work — a
  measurable oracle for which addresses are registered but unconfirmed.

  Guarded by all three buckets — address, IP and site-wide. See
  `check_mail_endpoint/4`.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_confirmation_resend_rate_limit("user@example.com", "192.168.1.1")
      :ok
  """
  def check_confirmation_resend_rate_limit(email, ip_address \\ nil) when is_binary(email) do
    check_mail_endpoint("confirmation_resend", email, ip_address)
  end

  @doc """
  Checks if password reset requests are within rate limit.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}` if the limit is exceeded.

  Password reset requests have moderate rate limits to prevent mass reset attacks
  while still allowing legitimate users to recover their accounts.

  Guarded by all three buckets — address, IP and site-wide. See
  `check_mail_endpoint/4`.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_password_reset_rate_limit("user@example.com", "192.168.1.1")
      :ok

      # After 3 requests in 5 minutes:
      iex> PhoenixKit.Users.RateLimiter.check_password_reset_rate_limit("user@example.com", "192.168.1.1")
      {:error, :rate_limit_exceeded}
  """
  def check_password_reset_rate_limit(email, ip_address \\ nil) when is_binary(email) do
    check_mail_endpoint("password_reset", email, ip_address)
  end

  @doc """
  Checks if registration attempts are within rate limit.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}` if the limit is exceeded.

  Two buckets always, narrowest first:
  - Per-email (prevents spam account creation with same email)
  - Per-IP (prevents mass account creation from single source)

  ## Options

    * `:site_wide` - `true` also charges the install's hourly sign-up cap
      (`registration_global_limit`), last, as the other mail-sending endpoints
      do (see `check_mail_endpoint/4`). Pass it for a request made by an
      anonymous visitor whose address nobody has proven: the public sign-up
      form, the request for a registration link. Default `false`, so a
      programmatic registration (a fixture, an import, an OAuth sign-up, the
      completion of a mailed link) cannot be stopped by, and cannot drain, a
      cap that exists to bound anonymous mail.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_registration_rate_limit("user@example.com", "192.168.1.1")
      :ok

      # After limit exceeded:
      iex> PhoenixKit.Users.RateLimiter.check_registration_rate_limit("user@example.com", "192.168.1.1")
      {:error, :rate_limit_exceeded}
  """
  def check_registration_rate_limit(email, ip_address \\ nil, opts \\ [])
      when is_binary(email) and is_list(opts) do
    check_mail_endpoint("registration", email, ip_address,
      site_wide: Keyword.get(opts, :site_wide, false)
    )
  end

  @doc """
  Charges the install's hourly sign-up cap (`registration_global_limit`) alone.

  For a caller that has already passed `check_registration_rate_limit/3`
  without `site_wide:` and now knows the request will send mail. The cap
  rations anonymous mail, so a submit that fails validation (a password too
  short) must not spend it: charged on every submit, a script posting forms
  that can never succeed closed sign-up for everybody.
  """
  @spec charge_registration_site_wide() :: :ok | {:error, :rate_limit_exceeded}
  def charge_registration_site_wide do
    config = get_config()

    charge_global(
      "registration",
      Keyword.get(config, :registration_global_window_ms),
      Keyword.get(config, :registration_global_limit)
    )
  end

  @doc """
  Checks if QR device-handoff login request creation is within rate limit.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}` if the limit is
  exceeded. IP-only (the desktop page is pre-auth, so there's no email to key on) — this guards
  against an anonymous visitor repeatedly minting `keyfob` requests (each one a live ETS entry)
  by hammering the public `/users/qr-login` page.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_qr_login_rate_limit("192.168.1.1")
      :ok
  """
  def check_qr_login_rate_limit(ip_address) when is_binary(ip_address) do
    config = get_config()

    ip = IpAddress.network(ip_address)
    key = "auth:qr_login:ip:#{ip}"
    limit = Keyword.get(config, :qr_login_limit)
    window = Keyword.get(config, :qr_login_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("qr_login", "ip:#{ip}", limit, window)
        error
    end
  end

  @doc """
  Checks if a cross-domain handoff may start (`PhoenixKit.Handoff`, the `start` step) from this
  address.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}`. IP-only and counted
  before anything is looked up, as every public endpoint is. The other steps of a handoff are not
  counted here: one handoff is one start. An unknown address (`nil`, `""`, `"unknown"`) is not
  limited, for the reason `check_passkey_login_rate_limit/1` gives.

  A refusal is logged at debug level: a NAT'd office or a flood from one address would otherwise
  write a warning per request.
  """
  def check_handoff_start_rate_limit(ip_address) when ip_address in [nil, "", "unknown"], do: :ok

  def check_handoff_start_rate_limit(ip_address) when is_binary(ip_address) do
    config = get_config()

    ip = IpAddress.network(ip_address)
    limit = Keyword.get(config, :handoff_start_limit)
    window = Keyword.get(config, :handoff_start_window_ms)

    handoff_hit("auth:handoff_start:ip:#{ip}", window, limit, "handoff start", "ip:#{ip}")
  end

  @doc """
  Checks if an account may have another handoff minted (`PhoenixKit.Handoff`, the `mint` step,
  which reads the session and writes a row).

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}`. A refusal is
  logged at debug level.
  """
  def check_handoff_mint_rate_limit(user_uuid) when is_binary(user_uuid) do
    config = get_config()

    limit = Keyword.get(config, :handoff_mint_limit)
    window = Keyword.get(config, :handoff_mint_window_ms)

    handoff_hit(
      "auth:handoff_mint:user:#{user_uuid}",
      window,
      limit,
      "handoff mint",
      "user:#{user_uuid}"
    )
  end

  @doc """
  Checks if an address may have another handoff minted (`PhoenixKit.Handoff`, the `mint` step),
  for a guest and a signed-in account alike: a guest has no account for
  `check_handoff_mint_rate_limit/1` to count.

  Returns `:ok` if the request is allowed, or `{:error, :rate_limit_exceeded}`. As many a minute as
  `handoff_start_limit` allows starts, since a mint follows a start from the same address. An
  unknown address (`nil`, `""`, `"unknown"`) is not limited. A refusal is logged at debug level.
  """
  def check_handoff_mint_ip_rate_limit(ip_address) when ip_address in [nil, "", "unknown"],
    do: :ok

  def check_handoff_mint_ip_rate_limit(ip_address) when is_binary(ip_address) do
    config = get_config()

    ip = IpAddress.network(ip_address)
    limit = Keyword.get(config, :handoff_mint_ip_limit)
    window = Keyword.get(config, :handoff_mint_ip_window_ms)

    handoff_hit("auth:handoff_mint:ip:#{ip}", window, limit, "handoff mint", "ip:#{ip}")
  end

  @doc """
  Takes the one mint a source proof (the `s` of a mint request, which `start` issued) is good for,
  per minute: the lifetime of the source cookie.

  A client that ignores the `Set-Cookie` which deletes that cookie can send it again within its
  minute, so the proof is also made single use in the database (the unique `source_proof_hash` of
  `PhoenixKit.Handoff.mint/1`). This bucket is the cheap first fence, **per node**: it refuses a
  replay before the scope is built (the pipeline has already looked the session token up), the
  host resolver is asked and the snapshots are taken, but it is neither shared between
  nodes nor exact (a fixed window, so a replay across the minute boundary is let through to the
  database, which refuses it). Returns `:ok` or `{:error, :rate_limit_exceeded}`.
  """
  def check_handoff_mint_proof_rate_limit(proof) when is_binary(proof) do
    handoff_hit(
      "auth:handoff_mint:proof:#{proof}",
      @handoff_proof_window_ms,
      1,
      "handoff mint",
      "a source proof"
    )
  end

  @doc """
  Takes a slot of the failed-redeem bucket of an address (`PhoenixKit.Handoff`, the `redeem`
  step), before the link is looked at.

  Like `check_login_rate_limit/2` it takes the slot up front, which is what bounds a parallel
  burst, and the caller hands it back with `release_handoff_redeem_slot/1` when the redeem
  succeeds: only failures stay counted. Returns `:ok` or `{:error, :rate_limit_exceeded}`; an
  unknown address is not limited. A refusal is logged at debug level.

  The count is exact except at a window boundary: the windows are fixed, so a slot taken in one
  window and handed back after the clock rolled to the next lowers the new window's count by one
  (never below zero), which is at most one extra failed attempt, once. Counting a failure only
  after it happened (a peek before, an increment after) would be exact, but every request of a
  parallel burst would read the same empty bucket before the first failure was counted, which is
  what taking the slot up front prevents; that is the worse error, so the slot stays up front.
  """
  def check_handoff_redeem_rate_limit(ip_address) when ip_address in [nil, "", "unknown"],
    do: :ok

  def check_handoff_redeem_rate_limit(ip_address) when is_binary(ip_address) do
    config = get_config()

    ip = IpAddress.network(ip_address)
    limit = Keyword.get(config, :handoff_redeem_failure_limit)
    window = Keyword.get(config, :handoff_redeem_failure_window_ms)

    handoff_hit("auth:handoff_redeem:ip:#{ip}", window, limit, "handoff redeem", "ip:#{ip}")
  end

  @doc """
  Hands back the slot `check_handoff_redeem_rate_limit/1` took, after the redeem succeeded.
  Never raises.
  """
  @spec release_handoff_redeem_slot(String.t() | nil) :: :ok
  def release_handoff_redeem_slot(ip_address) when ip_address in [nil, "", "unknown"], do: :ok

  def release_handoff_redeem_slot(ip_address) when is_binary(ip_address) do
    window = Keyword.get(get_config(), :handoff_redeem_failure_window_ms)
    release_slot("auth:handoff_redeem:ip:#{IpAddress.network(ip_address)}", window)
  end

  defp handoff_hit(key, window, limit, action, identifier) do
    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        Logger.debug(
          "PhoenixKit.RateLimiter: #{action} refused for #{identifier} " <>
            "(over #{limit} in #{format_window(window)})"
        )

        error
    end
  end

  @doc """
  Checks if a passkey sign-in answer is within rate limit.

  Returns `:ok` if the attempt is allowed, or `{:error, :rate_limit_exceeded}`. IP-only:
  the device answers before anyone is known. Checked before the passkey is looked up,
  as every public sign-in endpoint is, so the limit says nothing about which passkeys
  exist.

  An unknown address (`nil`, `""`, `"unknown"`) is not limited. On a host that
  passes no peer data to the socket every visitor has that one address, and a
  shared bucket of a few attempts a minute would refuse passkey sign-in to the
  whole site. `charge_ip/4` makes the same exception for the mail endpoints. The
  answer itself is a signature over a one-time challenge, so the limit is a
  brake on load, not what keeps a passkey safe.
  """
  def check_passkey_login_rate_limit(ip_address) when ip_address in [nil, "", "unknown"],
    do: :ok

  def check_passkey_login_rate_limit(ip_address) when is_binary(ip_address) do
    config = get_config()

    ip = IpAddress.network(ip_address)
    key = "auth:passkey_login:ip:#{ip}"
    limit = Keyword.get(config, :passkey_login_limit)
    window = Keyword.get(config, :passkey_login_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("passkey_login", "ip:#{ip}", limit, window)
        error
    end
  end

  @doc """
  Checks if referral code validation attempts are within rate limit.

  Returns `:ok` if the attempt is allowed, or `{:error, :rate_limit_exceeded}` if
  the limit is exceeded. IP-only: the registration form is pre-auth, so there is
  no account to key on.

  This is what makes a referral code hard to guess. `Auth.register_user/2`'s
  limiter sits behind referral validation, so a wrong code short-circuits before
  reaching it — leaving code checking unthrottled unless it is limited here.

  An unknown address (`nil`, `""`, `"unknown"`) is every such visitor at once, so it
  spends from a site-wide bucket of its own size (`referral_validation_global_limit`)
  and not from the one of a single address. The address is unknown when the
  endpoint does not pass `:peer_data` to the LiveView socket, and behind a reverse
  proxy when it does not pass `:x_headers` as well. With
  `connect_info: [:peer_data, :x_headers, session: ...]`, and a proxy that
  `:trusted_proxies` covers, each visitor is counted alone.

  That is for `nil` given to this function. `Referrals.validate_for_signup/2` called
  without an `:ip_address` does not ask it and applies no limit.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_referral_validation_rate_limit("192.168.1.1")
      :ok
  """
  def check_referral_validation_rate_limit(ip_address)
      when is_binary(ip_address) and ip_address not in ["", "unknown"] do
    config = get_config()

    ip = IpAddress.network(ip_address)
    key = "auth:referral_validation:ip:#{ip}"
    limit = Keyword.get(config, :referral_validation_limit)
    window = Keyword.get(config, :referral_validation_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("referral_validation", "ip:#{ip}", limit, window)
        error
    end
  end

  def check_referral_validation_rate_limit(_unknown) do
    config = get_config()

    charge_global(
      "referral_validation",
      Keyword.get(config, :referral_validation_global_window_ms),
      Keyword.get(config, :referral_validation_global_limit)
    )
  end

  @doc """
  Checks if a logged-in account's referral-code redemption attempts are within
  limit.

  Keyed on the account, not the IP: the invite-only screen sits *behind* login,
  so an attacker who can mint accounts gets a fresh IP-keyed bucket with every
  one. Without a per-account limit the screen is the same guessing oracle the
  registration form was, only cheaper to farm.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_referral_redemption_rate_limit("0193a5e4-0000-7000-8000-000000000001")
      :ok
  """
  def check_referral_redemption_rate_limit(user_uuid) when is_binary(user_uuid) do
    config = get_config()

    key = "auth:referral_redemption:user:#{user_uuid}"
    limit = Keyword.get(config, :referral_redemption_limit)
    window = Keyword.get(config, :referral_redemption_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("referral_redemption", "user:#{user_uuid}", limit, window)
        error
    end
  end

  def check_referral_redemption_rate_limit(_), do: :ok

  @doc """
  Checks if a logged-in account's mention access-request submissions are
  within limit.

  Keyed on the account: the request path is post-login, and the partial
  unique index only bounds repeats for one resource. Without a per-account
  limit a client can invent distinct uuids and fill the activity feed one
  row at a time.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.check_access_request_rate_limit("0193a5e4-0000-7000-8000-000000000001")
      :ok
  """
  def check_access_request_rate_limit(user_uuid) when is_binary(user_uuid) do
    config = get_config()

    key = "mentions:access_request:user:#{user_uuid}"
    limit = Keyword.get(config, :access_request_limit)
    window = Keyword.get(config, :access_request_window_ms)

    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation("access_request", "user:#{user_uuid}", limit, window)
        error
    end
  end

  def check_access_request_rate_limit(_), do: :ok

  @doc "Limits manager invites, including duplicates, per acting person and organization."
  def check_manager_invitation_rate_limit(person_uuid, organization_uuid) do
    config = get_config()

    check_rate_limit(
      "organization:invite:#{person_uuid}:#{organization_uuid}",
      config[:manager_invitation_window_ms],
      config[:manager_invitation_limit]
    )
  end

  @doc "Limits all organization-entry attempts, including no-ops, per root account."
  def check_organization_enter_rate_limit(user_uuid) do
    config = get_config()

    check_rate_limit(
      "organization:enter:#{user_uuid}",
      config[:organization_enter_window_ms],
      config[:organization_enter_limit]
    )
  end

  @doc """
  Limits the Amazon SES "Check regions" sweep per acting account, whatever key
  is typed and whether or not AWS accepts it. Without an account there is
  nothing to key on and nothing is limited: the forms require one.
  """
  @spec check_aws_region_check_rate_limit(String.t() | nil) ::
          :ok | {:error, :rate_limit_exceeded}
  def check_aws_region_check_rate_limit(user_uuid) when is_binary(user_uuid) do
    config = get_config()

    check_rate_limit(
      "aws:region_check:#{user_uuid}",
      config[:aws_region_check_window_ms],
      config[:aws_region_check_limit]
    )
  end

  def check_aws_region_check_rate_limit(_no_account), do: :ok

  @doc """
  Resets rate limit for a specific action and identifier.

  **DEPRECATED:** Hammer 7.x removed `delete_buckets` with no replacement.
  This function now returns an error as Backend.set/3 requires positive integers (cannot set to 0).

  Rate limits will naturally expire after their configured window period.

  ## Migration

  - **For testing**: Use `Application.put_env` to disable rate limiting
  - **For admin intervention**: Wait for the time window to expire
  - **For immediate reset**: Restart the application (clears ETS tables)

  See: https://hexdocs.pm/hammer/upgrade-v7.html

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.reset_rate_limit(:login, "email:user@example.com")
      {:error, :not_supported}
  """
  @deprecated "Hammer 7.x removed delete_buckets. Rate limits expire after their time window."
  def reset_rate_limit(_action, _identifier) do
    Logger.warning(
      "PhoenixKit.RateLimiter.reset_rate_limit/2 is deprecated. " <>
        "Rate limits expire automatically after their configured time window."
    )

    {:error, :not_supported}
  end

  @doc """
  Gets the remaining attempts for a specific action and identifier.

  Returns the number of attempts remaining before rate limit is exceeded.

  For login and registration actions, returns the email-based limit.
  For magic_link and password_reset, returns the limit for the email.

  Note: With Hammer 7.x, this uses the get/2 function to retrieve the current count.

  ## Examples

      iex> PhoenixKit.Users.RateLimiter.get_remaining_attempts(:login, "user@example.com")
      5

      iex> PhoenixKit.Users.RateLimiter.get_remaining_attempts(:magic_link, "user@example.com")
      3
  """
  def get_remaining_attempts(action, identifier) when is_atom(action) and is_binary(identifier) do
    identifier =
      if action in [:magic_link, :password_reset] do
        normalize_email(identifier)
      else
        # For login and registration, assume email identifier and add prefix
        "email:#{normalize_email(identifier)}"
      end

    config = get_config()
    key = "auth:#{action}:#{identifier}"

    {limit, window} =
      case action do
        :login ->
          {Keyword.get(config, :login_limit), Keyword.get(config, :login_window_ms)}

        :magic_link ->
          {Keyword.get(config, :magic_link_limit), Keyword.get(config, :magic_link_window_ms)}

        :password_reset ->
          {Keyword.get(config, :password_reset_limit),
           Keyword.get(config, :password_reset_window_ms)}

        :registration ->
          {Keyword.get(config, :registration_limit), Keyword.get(config, :registration_window_ms)}
      end

    # Hammer 7.x: Use get/2 to retrieve the current count
    # Backend.get/2 returns an integer directly (current count)
    count = Backend.get(key, window)
    max(0, limit - count)
  end

  @overview_actions ~w(login registration magic_link password_reset confirmation_resend)a

  @doc """
  The limits in force on the public sign-in and sign-up endpoints, with what
  the site-wide buckets hold right now. Read by Settings → Authorization →
  Abuse protection; reads the configuration and the counters, changes nothing.

  One map per endpoint:

      %{
        action: :registration,
        address: %{limit: 3, window_ms: 3_600_000},
        ip: %{limit: 10, window_ms: 3_600_000},
        site_wide: %{limit: 300, window_ms: 3_600_000, used: 12, resets_in_ms: 1_200_000}
      }

  `site_wide` is `nil` where the endpoint has no such cap (sign-in never has
  one: it sends nothing) or the cap is switched off. `used` counts this node
  only, like every bucket here.
  """
  @spec overview() :: [map()]
  def overview do
    config = get_config()
    Enum.map(@overview_actions, &overview_row(&1, config))
  end

  defp overview_row(:login, config) do
    limit = Keyword.get(config, :login_limit)
    window = Keyword.get(config, :login_window_ms)

    %{
      action: :login,
      address: %{limit: limit, window_ms: window},
      # The multiplier `hit_login_ip/3` applies.
      ip: %{limit: limit * 3, window_ms: window},
      site_wide: nil
    }
  end

  defp overview_row(action, config) do
    %{
      action: action,
      address: %{
        limit: Keyword.get(config, :"#{action}_limit"),
        window_ms: Keyword.get(config, :"#{action}_window_ms")
      },
      ip: %{
        limit: Keyword.get(config, :"#{action}_ip_limit"),
        window_ms: Keyword.get(config, :"#{action}_ip_window_ms")
      },
      site_wide:
        site_wide_state(
          action,
          Keyword.get(config, :"#{action}_global_limit"),
          Keyword.get(config, :"#{action}_global_window_ms")
        )
    }
  end

  defp site_wide_state(_action, limit, _window) when limit in [nil, false], do: nil

  defp site_wide_state(action, limit, window) do
    %{
      limit: limit,
      window_ms: window,
      used: min(global_count(action, window), limit),
      # Hammer's windows are fixed: aligned to the clock, not to the first hit.
      resets_in_ms: window - rem(System.system_time(:millisecond), window)
    }
  end

  # A page must render whatever state the limiter is in.
  defp global_count(action, window) do
    Backend.get("auth:#{action}:global", window)
  rescue
    _ -> 0
  end

  # Private functions

  # The three public endpoints that SEND MAIL on an unauthenticated request,
  # each guarded by the same three buckets, charged narrowest first:
  #
  #   1. the address — stops one victim being hammered;
  #   2. the IP — stops a spray, where ten thousand addresses each take a single
  #      hit and no address bucket ever fires;
  #   3. the install — the total this site will send in an hour, whoever asks.
  #      A botnet with a fresh address and a fresh IP per request walks through
  #      the first two; only this one bounds the mail bill.
  #
  # ORDER IS LOAD-BEARING, and specifically the global bucket goes LAST, charged
  # only by a request the narrower two already allowed. A bucket counts the hit
  # whether or not anything else refused, so charging the site-wide one up front
  # would let an attacker hammering a SINGLE address — already refused, sending
  # nothing — drain the allowance for everybody else. Charged last it counts
  # mail this install would actually send, which is the thing being rationed,
  # and draining it costs an attacker a fresh address AND a fresh IP per hit.
  #
  # Registration is the fourth, with one difference: only its public doors
  # charge the site-wide bucket (`site_wide: false` otherwise — see
  # `check_registration_rate_limit/3`).
  defp check_mail_endpoint(action, email, ip_address, opts \\ []) do
    config = get_config()
    email = normalize_email(email)

    with :ok <-
           charge(
             address_key(action, email),
             Keyword.get(config, :"#{action}_window_ms"),
             Keyword.get(config, :"#{action}_limit"),
             action,
             email
           ),
         :ok <-
           charge_ip(
             action,
             ip_address,
             Keyword.get(config, :"#{action}_ip_window_ms"),
             Keyword.get(config, :"#{action}_ip_limit")
           ) do
      if Keyword.get(opts, :site_wide, true) do
        charge_global(
          action,
          Keyword.get(config, :"#{action}_global_window_ms"),
          Keyword.get(config, :"#{action}_global_limit")
        )
      else
        :ok
      end
    end
  end

  # Registration's address bucket has always carried an `email:` segment, and
  # `get_remaining_attempts/2` reads it under that name.
  defp address_key("registration", email), do: "auth:registration:email:#{email}"
  defp address_key(action, email), do: "auth:#{action}:#{email}"

  defp charge(key, window, limit, action, identifier) do
    case check_rate_limit(key, window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        log_rate_limit_violation(action, identifier, limit, window)
        error
    end
  end

  # No address to key on — the endpoint still has its own bucket, and its
  # global one. Refusing instead would lock out every visitor on a host whose
  # endpoint does not thread peer data through to the socket, which is the same
  # call `check_login_rate_limit/2` makes.
  defp charge_ip(_action, ip, _window, _limit) when ip in [nil, "", "unknown"], do: :ok

  defp charge_ip(action, ip_address, window, limit) do
    ip = IpAddress.network(ip_address)
    charge("auth:#{action}:ip:#{ip}", window, limit, action, "ip:#{ip}")
  end

  defp charge_global(_action, _window, limit) when limit in [nil, false], do: :ok

  defp charge_global(action, window, limit) do
    case check_rate_limit("auth:#{action}:global", window, limit) do
      :ok ->
        :ok

      {:error, :rate_limit_exceeded} = error ->
        # Louder than the others on purpose: this one refuses everybody, so it
        # is either an attack in progress or a limit set too low, and an
        # operator needs to know which.
        Logger.error(
          "PhoenixKit.RateLimiter: SITE-WIDE limit reached for #{action} — " <>
            "#{limit} in #{format_window(window)}. Every #{action} request is now " <>
            "refused for all users until the window rolls. Investigate, or raise " <>
            ":#{action}_global_limit."
        )

        error
    end
  end

  defp check_rate_limit(key, window_ms, limit) do
    # Hammer 7.x: Backend.hit/3 returns {:allow, count} or {:deny, retry_after}
    case Backend.hit(key, window_ms, limit) do
      {:allow, _count} ->
        :ok

      {:deny, _retry_after_ms} ->
        {:error, :rate_limit_exceeded}
    end
  end

  defp normalize_email(email) do
    email
    |> String.trim()
    |> String.downcase()
  end

  def get_config do
    PhoenixKit.Config.get(__MODULE__, [])
    |> Keyword.merge(@default_config, fn _k, v1, _v2 -> v1 end)
  end

  defp log_rate_limit_violation(action, identifier, limit, window_ms) do
    window_description = format_window(window_ms)

    Logger.warning(
      "PhoenixKit.RateLimiter: Rate limit exceeded for #{action} - " <>
        "#{identifier} exceeded #{limit} attempts in #{window_description}"
    )
  end

  defp format_window(ms) when ms < 60_000, do: "#{div(ms, 1000)} seconds"
  defp format_window(ms) when ms < 3_600_000, do: "#{div(ms, 60_000)} minutes"
  defp format_window(ms), do: "#{div(ms, 3_600_000)} hours"
end
