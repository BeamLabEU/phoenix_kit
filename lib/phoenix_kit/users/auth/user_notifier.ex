defmodule PhoenixKit.Users.Auth.UserNotifier do
  @moduledoc """
  User notification system for PhoenixKit authentication workflows.

  This module handles email delivery for user authentication and account management workflows,
  including account confirmation, password reset, and email change notifications.

  ## Email Types

  - **Confirmation instructions**: Sent during user registration
  - **Password reset instructions**: Sent when user requests password reset
  - **Email update instructions**: Sent when user changes their email address

  ## Configuration

  Configure your mailer in your application config:

      config :phoenix_kit, PhoenixKit.Mailer,
        adapter: Swoosh.Adapters.SMTP,
        # ... other adapter configuration

  ## Customization

  Override this module in your application to customize email templates
  and delivery behavior while maintaining the same function signatures.
  """
  use Gettext, backend: PhoenixKitWeb.Gettext

  import Swoosh.Email

  require Logger

  alias PhoenixKit.API.ModuleLabel
  alias PhoenixKit.Email.Content
  alias PhoenixKit.Email.CoreTemplates
  alias PhoenixKit.Mailer
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.LoginAttempts
  alias PhoenixKit.Users.MagicLinkRegistration
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKit.Utils.TimeZone

  # How much of an application's own name the email about a new connection shows.
  @app_name_limit 60

  # Every templated auth email resolves identically and differs only in its
  # name, its variables and its default copy — so the resolution and the send
  # live here once instead of five times.
  #
  # `recipient` is what the locale is resolved from (a user struct, or a bare
  # address where no account exists yet); `address` is who it is sent to. They
  # differ only on the magic-link registration path.
  #
  # `opts[:locale]` is the language decided by the caller (`Auth` decides it
  # once, for the text and the link alike); without it, the recipient's.
  defp deliver_templated(recipient, address, name, variables, defaults, opts \\ [])

  defp deliver_templated(_recipient, nil, _name, _variables, _defaults, _opts),
    do: {:ok, %{suppressed: true}}

  defp deliver_templated(recipient, address, name, variables, defaults, opts) do
    recipient
    |> build_templated(address, name, variables, defaults, opts)
    |> deliver_built(template_name: name, user_uuid: recipient_uuid(recipient))
  rescue
    # A template that cannot be rendered (a broken stored template, a Markdown
    # library without its parser) or an adapter that raises must come back as
    # `{:error, _}`: every caller (registration, OAuth sign-up, password reset,
    # magic link) handles that and would otherwise crash AFTER the account or
    # the token was saved — and a crash only for registered addresses tells a
    # visitor which addresses have accounts. Only the exception's module is
    # kept: messages can carry the rendered body (single-use tokens) or, from
    # an adapter's config check, credentials.
    error ->
      Logger.error(
        "[PhoenixKit.UserNotifier] #{inspect(name)} mail not sent: #{inspect(error.__struct__)}"
      )

      {:error, {:render_failed, error.__struct__}}
  catch
    :exit, _reason ->
      Logger.error("[PhoenixKit.UserNotifier] #{inspect(name)} mail not sent: exit")
      {:error, {:render_failed, :exit}}
  end

  # Resolves the content and builds the message; nothing is handed to the
  # mailer yet.
  defp build_templated(recipient, address, name, variables, defaults, opts \\ []) do
    content = Content.resolve(name, recipient, variables, defaults, Keyword.take(opts, [:locale]))

    new()
    |> to(address || [])
    |> from({get_from_name(), get_from_email()})
    |> subject(content.subject)
    |> text_body(content.text)
    |> html_body(content.html)
  end

  @doc """
  Hands a message built here (`build_welcome/1`) to the mailer — the
  configured parent application mailer if there is one, otherwise
  PhoenixKit's built-in one.

  `opts` names the message for email tracking: `:template_name` (the
  template it was built from; default `"user_notification"`) and `:user_uuid`
  (the account it is for; default none).

  `{:error, reason}` means the mailer refused it: it was not sent.
  """
  @spec deliver_built(Swoosh.Email.t(), keyword()) :: {:ok, Swoosh.Email.t()} | {:error, term()}
  def deliver_built(%Swoosh.Email{} = email, opts \\ []) do
    result =
      Mailer.deliver_email(email,
        user_uuid: Keyword.get(opts, :user_uuid),
        template_name: Keyword.get(opts, :template_name, "user_notification"),
        campaign_id: "authentication"
      )

    with {:ok, _metadata} <- result, do: {:ok, email}
  end

  # The account a templated mail is for, when there is one (a magic-link
  # registration goes to a bare address).
  defp recipient_uuid(%User{uuid: uuid}), do: uuid
  defp recipient_uuid(_recipient), do: nil

  # One sender resolution for every kit email: `PhoenixKit.Mailer`'s (it treats
  # a blank Sender Identity field as unset, as the settings page promises).
  defp get_from_email, do: Mailer.get_from_email()
  defp get_from_name, do: Mailer.get_from_name()

  @doc """
  Deliver instructions to confirm account.
  """
  def deliver_confirmation_instructions(user, url, opts \\ []) do
    deliver_templated(
      user,
      User.delivery_email(user),
      "register",
      %{"user_email" => User.delivery_email(user), "confirmation_url" => url},
      &CoreTemplates.register_defaults/0,
      opts
    )
  end

  @doc """
  Deliver instructions to reset a user password.
  """
  def deliver_reset_password_instructions(user, url, opts \\ []) do
    deliver_templated(
      user,
      User.delivery_email(user),
      "reset_password",
      %{"user_email" => User.delivery_email(user), "reset_url" => url},
      &CoreTemplates.reset_password_defaults/0,
      opts
    )
  end

  @doc """
  Deliver instructions to update a user email.
  """
  def deliver_update_email_instructions(user, url, opts \\ []) do
    deliver_templated(
      user,
      User.delivery_email(user),
      "update_email",
      %{"user_email" => User.delivery_email(user), "update_url" => url},
      &CoreTemplates.update_email_defaults/0,
      opts
    )
  end

  @doc """
  Builds and delivers the welcome email to `user` in one call.

  The welcome email itself is sent by `PhoenixKit.Users.WelcomeEmailWorker`
  (see `PhoenixKit.Users.WelcomeEmail` for when and how often), which uses
  `build_welcome/1` and `deliver_built/1` separately.
  """
  def deliver_welcome(user) do
    # Through `deliver_templated/6`, like every other `deliver_*`: a template
    # that cannot be rendered is an `{:error, _}` here, not a raise.
    deliver_templated(
      user,
      User.delivery_email(user),
      "welcome",
      CoreTemplates.welcome_variables(User.delivery_email(user) || ""),
      &CoreTemplates.welcome_defaults/0
    )
  end

  @doc """
  The welcome email for `user`, built but not sent — so
  `PhoenixKit.Users.WelcomeEmailWorker` can tell a failure before the mailer
  (nothing sent) from one during delivery (unknown).
  """
  @spec build_welcome(map()) :: Swoosh.Email.t()
  def build_welcome(user) do
    build_templated(
      user,
      User.delivery_email(user),
      "welcome",
      CoreTemplates.welcome_variables(User.delivery_email(user) || ""),
      &CoreTemplates.welcome_defaults/0
    )
  end

  @doc """
  Deliver organization invitation email to a new (unregistered) user.

  Sends a registration link containing the invitation token so the invitee
  can register and automatically join the organization on email confirmation.
  """
  def deliver_organization_invitation(email, organization_name, registration_url) do
    deliver_templated(
      email,
      email,
      "organization_invitation",
      %{
        "user_email" => email,
        "organization_name" => organization_name,
        "registration_url" => registration_url
      },
      &CoreTemplates.organization_invitation_defaults/0
    )
  end

  @doc "Delivers a manager invitation, with a sign-in or registration link for the invitee."
  def deliver_manager_invitation(email, organization_name, invitation_url) do
    deliver_templated(
      email,
      email,
      "organization_manager_invitation",
      %{
        "user_email" => email,
        "organization_name" => organization_name,
        "invitation_url" => invitation_url
      },
      &CoreTemplates.organization_manager_invitation_defaults/0
    )
  end

  @doc "Delivers an invitation to act for an organization without managing it."
  def deliver_link_invitation(email, organization_name, relationship_name, invitation_url) do
    deliver_templated(
      email,
      email,
      "organization_link_invitation",
      %{
        "user_email" => email,
        "organization_name" => organization_name,
        "relationship_name" => relationship_name,
        "invitation_url" => invitation_url
      },
      &CoreTemplates.organization_link_invitation_defaults/0
    )
  end

  @doc """
  Deliver magic link registration instructions.

  Accepts a user struct or a bare address: on this path the account does not
  exist yet, so there may be no stored locale preference to resolve.
  """
  def deliver_magic_link_registration(user_or_email, url, opts \\ []) do
    email =
      case user_or_email do
        %{email: email} -> email
        email when is_binary(email) -> email
      end

    deliver_templated(
      user_or_email,
      email,
      "magic_link_registration",
      %{
        "user_email" => email,
        "registration_url" => url,
        "expiry_minutes" => to_string(MagicLinkRegistration.get_expiry_minutes())
      },
      &CoreTemplates.magic_link_registration_defaults/0,
      opts
    )
  end

  @doc """
  Deliver a "new login detected" security alert.

  Sent by `PhoenixKit.Users.LoginAlerts` when a login is seen from a
  device (IP + user-agent pair) not previously associated with the
  account. `attrs` carries `:ip_address`, `:browser`, `:os` (either may be
  `nil`), `:location` (a "City, Country" string, or `nil` if geolocation
  didn't resolve), and `:first_seen_at` (a `DateTime`).
  """
  def deliver_new_login_alert(user, attrs) do
    if Auth.unsolicited_mail_allowed?(user),
      do: do_deliver_new_login_alert(user, attrs),
      else: {:ok, %{suppressed: true}}
  end

  defp do_deliver_new_login_alert(user, attrs) do
    browser_os = [attrs[:browser], attrs[:os]] |> Enum.filter(& &1) |> Enum.join(" on ")

    # The winning content layer is rendered in the recipient's locale, so the
    # strings built here have to be too — otherwise a German reader gets
    # "Unknown" in whichever locale the signing-in request happened to be
    # served in.
    variables =
      RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fn ->
        %{
          "user_email" => User.delivery_email(user),
          "login_time" => login_time(user, attrs.first_seen_at),
          "ip_address" => attrs.ip_address,
          "location" => CoreTemplates.location_line(attrs[:location]),
          "browser_os" => (browser_os == "" && gettext("Unknown")) || browser_os,
          # The line that separates "my new laptop" from "someone finally
          # guessed it". Empty (not "0") when there is nothing to report, and
          # it carries its own trailing blank line so the paragraph collapses
          # cleanly instead of leaving a gap.
          "failed_attempts" => failed_attempts_note(user),
          # The one email that reaches a genuinely compromised account was, until
          # now, the one with no way to act on it: it said "change your password
          # immediately" and gave the reader nothing to click.
          "security_url" => Routes.base_url() <> Routes.user_settings_path(tab: "sessions")
        }
      end)

    deliver_templated(
      user,
      User.delivery_email(user),
      "new_login_alert",
      variables,
      &CoreTemplates.new_login_alert_defaults/0
    )
  end

  @doc """
  Warns `user` that their account is being hammered.

  Sent when failures cross `failed_login_alert_threshold` inside an hour, at
  most once a day per account — `PhoenixKit.Users.LoginAttempts` owns both
  gates. Unlike the new-device alert, nothing here means a sign-in SUCCEEDED;
  the point is to reach the reader while it is still only attempts.
  """
  def deliver_failed_login_alert(user, attrs) do
    if Auth.unsolicited_mail_allowed?(user),
      do: do_deliver_failed_login_alert(user, attrs),
      else: {:ok, %{suppressed: true}}
  end

  defp do_deliver_failed_login_alert(user, attrs) do
    variables =
      RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fn ->
        %{
          "user_email" => User.delivery_email(user),
          "attempt_count" => Integer.to_string(attrs.count),
          "window_hours" => Integer.to_string(attrs.window_hours),
          "security_url" => Routes.base_url() <> Routes.user_settings_path(tab: "security")
        }
      end)

    deliver_templated(
      user,
      User.delivery_email(user),
      "failed_login_alert",
      variables,
      &CoreTemplates.failed_login_alert_defaults/0
    )
  end

  # 24 hours, not "since your last successful sign-in": the latter needs a
  # timestamp core does not keep, and the fixed window answers the question the
  # reader actually has — does this sign-in look like the end of an attack?
  defp failed_attempts_note(user) do
    since = DateTime.add(DateTime.utc_now(), -86_400, :second)

    user |> LoginAttempts.count_for_user_since(since) |> CoreTemplates.failed_attempts_note()
  end

  # The line exists so the reader can answer "was that me?", which nobody can
  # do against UTC. Rendered in their own timezone (their preference, else the
  # site's) and named, so the number is not ambiguous.
  #
  # Date and time are formatted separately because
  # `Utils.Date.format_datetime_with_user_timezone/2` returns the date ALONE --
  # it ends in `format_datetime/2`, which drops to `NaiveDateTime.to_date/1`.
  # This is the same pairing the admin lists use.
  @doc """
  Tells `user` a passkey was added to their account (`PhoenixKit.Users.Passkeys`).

  A passkey is a standing way back in, so this is the email an account holder needs
  when it was not them.
  """
  def deliver_passkey_added(user, attrs) do
    if Auth.unsolicited_mail_allowed?(user),
      do: do_deliver_passkey_added(user, attrs),
      else: {:ok, %{suppressed: true}}
  end

  defp do_deliver_passkey_added(user, attrs) do
    variables =
      RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fn ->
        %{
          "user_email" => User.delivery_email(user),
          "passkey_name" => attrs.name,
          "time" => login_time(user, attrs.at),
          "browser_os" =>
            (attrs[:browser_os] in [nil, ""] && gettext("Unknown")) || attrs.browser_os,
          "security_url" => Routes.base_url() <> Routes.user_settings_path(tab: "security")
        }
      end)

    deliver_templated(
      user,
      User.delivery_email(user),
      "passkey_added",
      variables,
      &CoreTemplates.passkey_added_defaults/0
    )
  end

  @doc """
  Tells `user` a passkey was removed from their account, by them or by an
  administrator (`attrs.by_owner?`).
  """
  def deliver_passkey_removed(user, attrs) do
    if Auth.unsolicited_mail_allowed?(user),
      do: do_deliver_passkey_removed(user, attrs),
      else: {:ok, %{suppressed: true}}
  end

  defp do_deliver_passkey_removed(user, attrs) do
    variables =
      RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fn ->
        %{
          "user_email" => User.delivery_email(user),
          "passkey_name" => attrs.name,
          "time" => login_time(user, DateTime.utc_now() |> DateTime.truncate(:second)),
          "removed_by" =>
            if(attrs.by_owner?, do: gettext("You"), else: gettext("An administrator")),
          "security_url" => Routes.base_url() <> Routes.user_settings_path(tab: "security")
        }
      end)

    deliver_templated(
      user,
      User.delivery_email(user),
      "passkey_removed",
      variables,
      &CoreTemplates.passkey_removed_defaults/0
    )
  end

  @doc """
  Tells `user` an application was connected to their account through the OAuth sign-in
  (`PhoenixKit.API.OAuth.ConnectedMail` sends it once, when the connection is activated).

  `attrs`: `name` (what the application called itself; the email shows it in quotes, cut to 60
  characters, quote characters inside it dropped), `host` (where its answers go),
  `rights` (one entry per module: `key`, `name`, `read?`, `write?`), `expires_at`, `at`, `ip`
  (or `nil`) and `waiting?` (the connection does nothing until an Owner approves it). There is
  no switch for this email: it is the account holder's way to learn of an application they did
  not connect.
  """
  def deliver_app_connected(user, attrs) do
    if Auth.unsolicited_mail_allowed?(user),
      do: do_deliver_app_connected(user, attrs),
      else: {:ok, %{suppressed: true}}
  end

  defp do_deliver_app_connected(user, attrs) do
    variables =
      RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fn ->
        %{
          "user_email" => User.delivery_email(user),
          "app_name" => app_name_text(attrs[:name]),
          "app_host" => (attrs[:host] in [nil, ""] && gettext("Unknown")) || attrs.host,
          "rights" => rights_line(attrs.rights),
          "expires" => login_time(user, attrs.expires_at),
          "time" => login_time(user, attrs.at),
          "ip_address" => (attrs[:ip] in [nil, ""] && gettext("Unknown")) || attrs.ip,
          "state" => CoreTemplates.app_connected_state(attrs.waiting?),
          "connections_url" => CoreTemplates.app_connected_url()
        }
      end)

    deliver_templated(
      user,
      User.delivery_email(user),
      "app_connected",
      variables,
      &CoreTemplates.app_connected_defaults/0
    )
  end

  # The name is the application's own and unchecked: a long one is cut and the whole is quoted,
  # so it reads as the application's words and not as a sentence of the site.
  # Quote characters inside it are dropped first, so the name cannot close the quotes and go on
  # as the site's own words.
  defp app_name_text(name) when is_binary(name) do
    case name |> String.replace(~r/["“”„«»]/u, "") |> String.trim() do
      "" -> gettext("Unknown")
      clean -> quoted(clean)
    end
  end

  defp app_name_text(_name), do: gettext("Unknown")

  defp quoted(name) do
    shown =
      if String.length(name) > @app_name_limit,
        do: String.slice(name, 0, @app_name_limit) <> "…",
        else: name

    ~s("#{shown}")
  end

  defp rights_line(rights) do
    Enum.map_join(rights, ", ", fn %{key: key, name: name} = right ->
      label = ModuleLabel.label(%{key: key, name: name})
      CoreTemplates.app_connected_right(label, right.read?, right.write?)
    end)
  end

  defp login_time(user, at) do
    date = UtilsDate.format_date_with_user_timezone(at, user)
    time = UtilsDate.format_time_with_user_timezone(at, user)

    "#{date} #{time} #{zone_suffix(at, UtilsDate.get_user_timezone(user))}"
  end

  # An IANA zone knows its own abbreviation for the instant being shown ("CEST"
  # in summer, "CET" in winter); a legacy numeric offset does not, so it falls
  # back to the "UTC+05:00" label. Never the raw `zone_abbr` for the numeric
  # case: `TimeZone.shift/2` adds seconds there and leaves the struct saying
  # "UTC", which would label a shifted clock as UTC.
  defp zone_suffix(%DateTime{} = at, zone) do
    if TimeZone.identifier?(zone) do
      %DateTime{zone_abbr: abbr} = TimeZone.shift(at, zone)
      abbr
    else
      TimeZone.label(zone)
    end
  end

  defp zone_suffix(_at, zone), do: TimeZone.label(zone)
end
