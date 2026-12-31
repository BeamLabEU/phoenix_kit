defmodule PhoenixKit.Notifications.Channels.Email do
  @moduledoc """
  Email notification channel — delivers a user's notifications to their account
  email address via `PhoenixKit.Mailer`.

  Unlike Telegram, email needs **no setup**: every user has an account email, so
  `configured?/2` is always true and the Email column is available from the
  start. There's no per-user connection or config beyond the routing/cadence the
  matrix + aggregation popup write.

  The message is core's `notification` email (`PhoenixKit.Email.Content`), so
  it is sent in the shared layout with the site's branding, can be rewritten
  with override files like any other email, and shows in the admin preview.
  Its variables are `{{subject}}` (the notification's title, or the start of
  its text, on one line), `{{text}}`, `{{quote}}` (the message it carries,
  with its writer's name — a comment, a reason — empty when none), `{{url}}`
  and `{{action_label}}` (the button: the module's label or "Open"; both
  empty when the notification has no link), `{{reason}}` (the setting line
  that sent it, "You get this because “…” is on."), `{{settings_url}}` and
  `{{settings_label}}` ("Change") — all already rendered in the reader's
  language; the last three empty when no line owns the notification. The
  default is Markdown: a button, and the same words in the text version.

  ## A type's own email

  A type can name a function that supplies its email instead
  (`email: {MyApp.Notifications, :email}`, see
  `PhoenixKit.Notifications.Types`). It is called in the delivery job, in the
  reader's language, as `email(notification, user)`, and answers:

    * `{:template, name, variables, opts}` — this template is sent with
      `PhoenixKit.Mailer.send_from_template/4`. `reason`, `settings_url` and
      `settings_label` are added to `variables` unless it sets them, and
      `locale`, `user_uuid` and `category` to `opts`. The address is core's to
      pick, never the function's.
    * `:default` — core's `notification` email.
    * `:skip` — nothing is sent: it is no longer worth it.

  The address check, `Auth.unsolicited_mail_allowed?/1`, retries and error
  handling stay core's. A function that raises, or answers anything else, fails
  the job, which is retried like a send that failed. A digest always uses core's
  email. So does a notification whose reader can no longer see what it is about
  (the type's `visible` check): the function might quote it. What an operator
  writes in Settings → Notification messages is core's email, so it does not
  change a type's own template.
  """

  @behaviour PhoenixKit.Notifications.Channel

  use Gettext, backend: PhoenixKitWeb.Gettext

  import Swoosh.Email

  require Logger

  alias PhoenixKit.Email.Content
  alias PhoenixKit.Email.CoreTemplates
  alias PhoenixKit.Mailer
  alias PhoenixKit.Mailer.Redaction
  alias PhoenixKit.Notifications.Messages
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.RecipientLocale

  @impl true
  def key, do: "email"

  @impl true
  def label, do: gettext("Email")

  @impl true
  def icon, do: "hero-envelope"

  # Always available — nothing to connect. (A user with no address can't be
  # reached, but that's a delivery-time miss, not a configuration state.)
  @impl true
  def configured?(_user_uuid, _config), do: true

  @impl true
  def deliver(envelope, _config) do
    user = Auth.get_user(envelope.recipient_uuid)

    case User.delivery_email(user) do
      # An address nobody has proven gets no notification mail
      # (`Auth.unsolicited_mail_allowed?/1`). `:ok`, not an error: the
      # channel must work once they confirm.
      address when is_binary(address) and address != "" ->
        if Auth.unsolicited_mail_allowed?(user),
          do: send_own_or_core(user, address, envelope),
          else: :ok

      # No address YET: one delivery dropped, never the channel switched off
      # (a permanent error would keep it off after an address is added).
      _ ->
        {:error, {:dropped, :no_recipient_email}}
    end
  end

  @impl true
  def validate_config(config) when is_map(config), do: {:ok, config}

  # --- Internals ------------------------------------------------------------

  defp send_own_or_core(user, address, envelope) do
    case own_email(user, envelope) do
      :default ->
        send_email(user, address, envelope)

      :skip ->
        :ok

      {:template, name, variables, opts} ->
        send_own(user, address, envelope, name, variables, opts)

      {:failed, what} ->
        {:error, {:transient, {:email_callback_failed, what}}}
    end
  end

  # What the type's own `email` function wants sent. Asked only for a single
  # notification its reader may still see in full.
  defp own_email(user, %{notification: %Notification{} = notification} = envelope) do
    with true <- Map.get(envelope, :visible, true),
         {mod, fun} <- Types.callback(envelope.type_key, :email) do
      call_own(mod, fun, notification, user)
    else
      _ -> :default
    end
  end

  defp own_email(_user, _envelope), do: :default

  # Logged and returned by the failure's class only: Oban keeps what a job
  # returns, and a message can quote what was read.
  defp call_own(mod, fun, notification, user) do
    case apply(mod, fun, [notification, user]) do
      answer when answer in [:default, :skip] ->
        answer

      {:template, name, %{} = variables, opts} when is_binary(name) ->
        if Keyword.keyword?(opts),
          do: {:template, name, stringify_keys(variables), opts},
          else: own_failed(mod, fun, "unexpected answer")

      _other ->
        own_failed(mod, fun, "unexpected answer")
    end
  rescue
    e -> own_failed(mod, fun, inspect(e.__struct__))
  catch
    kind, _reason -> own_failed(mod, fun, to_string(kind))
  end

  defp own_failed(mod, fun, what) do
    Logger.warning("[Channels.Email] #{inspect(mod)}.#{fun}/2 failed: #{what}")
    {:failed, what}
  end

  defp send_own(user, address, envelope, name, variables, opts) do
    variables = Map.merge(reason_variables(envelope), variables)

    opts =
      [locale: locale(user, envelope), user_uuid: user.uuid, category: "notifications"]
      |> Keyword.merge(opts)

    name |> Mailer.send_from_template(recipient(user, address), variables, opts) |> result()
  end

  defp recipient(user, address) do
    case User.full_name(user) do
      name when is_binary(name) and name != "" -> {name, address}
      _ -> address
    end
  end

  defp stringify_keys(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  # The line that sent it and the link to its switch.
  defp reason_variables(envelope) do
    %{
      "reason" => Map.get(envelope, :reason) || "",
      "settings_url" => Map.get(envelope, :reason_url) || "",
      "settings_label" => settings_label(envelope)
    }
  end

  defp locale(user, envelope),
    do: envelope[:content_locale] || envelope[:locale] || RecipientLocale.for_rendering(user)

  defp send_email(user, address, envelope) do
    locale = locale(user, envelope)

    content =
      Content.resolve(
        "notification",
        user,
        Map.merge(reason_variables(envelope), %{
          "subject" => subject_for(envelope),
          "text" => envelope.text,
          "quote" => Map.get(envelope, :quote) || "",
          "url" => envelope.url || "",
          "action_label" => action_label(envelope)
        }),
        fn ->
          CoreTemplates.notification_defaults(
            link: action_label(envelope) != "",
            reason: settings_label(envelope) != ""
          )
        end,
        # What an operator saved in Settings → Notifications → Messages,
        # for this type and the reader's language, over everything else.
        locale: locale,
        overrides:
          Messages.for_message(
            Map.get(envelope, :type_key),
            "email",
            locale
          )
      )

    email =
      new()
      |> to(address)
      |> from({Mailer.get_from_name(), Mailer.get_from_email()})
      |> subject(content.subject)
      |> text_body(trim(content.text))
      |> html_body(content.html)

    email |> Mailer.deliver_email(category: "notifications") |> result()
  end

  defp result(sent) do
    case sent do
      {:ok, _} -> :ok
      # A blocklisted recipient (hard bounce / complaint) won't recover on
      # retry, but an admin can lift the block: drop this one, keep the channel.
      {:error, {:blocked, reason}} -> {:error, {:dropped, {:blocked, reason}}}
      # The adapter raised or exited mid-send, so the relay may already have
      # the message: a retry could send it twice. At most once, like the
      # welcome email (`{:not_sent, _}` is a certain non-send and is retried).
      {:error, {:delivery_exception, _} = reason} -> {:error, {:dropped, Redaction.term(reason)}}
      # Returned by the delivery job, so Oban writes it into the job's errors.
      {:error, reason} -> {:error, {:transient, Redaction.term(reason)}}
    end
  end

  # One line, never more: a line break in a subject is a header injection
  # waiting to happen, and mail clients show only the first line anyway.
  defp subject_for(%{title: title}) when is_binary(title) and title != "", do: one_line(title)
  defp subject_for(%{text: text}), do: text |> one_line() |> String.slice(0, 120)

  defp one_line(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  # The button's label: the module's ("Open task"), else "Open"; empty with
  # no link, so the button's paragraph is left out.
  defp action_label(%{url: url} = envelope) when is_binary(url) and url != "" do
    case Map.get(envelope, :action_label) do
      label when is_binary(label) and label != "" -> label
      _ -> gettext("Open")
    end
  end

  defp action_label(_envelope), do: ""

  defp settings_label(envelope) do
    if is_binary(Map.get(envelope, :reason_url)) and envelope.reason_url != "",
      do: gettext("Change"),
      else: ""
  end

  # A notification without a link leaves the default's `{{url}}` line empty.
  # An empty variable (no quote, no reason) leaves its blank lines behind.
  defp trim(text) when is_binary(text),
    do: text |> String.replace(~r/\n{3,}/, "\n\n") |> String.trim_trailing()

  defp trim(text), do: text
end
