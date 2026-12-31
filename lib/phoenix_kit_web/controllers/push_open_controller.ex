defmodule PhoenixKitWeb.PushOpenController do
  @moduledoc """
  Where a push notification's click lands: `<prefix>/notifications/open/:handle`
  (`PhoenixKit.Notifications.Push`). The handle is opaque and encrypted (the
  account it is for, the link, whether it is a summary, an expiry).

  With the browser's own session:

    1. **the account in use is the one it is for** → the notification (the
       inbox for a summary, when the account may open the inbox);
    2. **it is for another account signed in to this browser, and this
       browser may switch to it** (`MultiSession.gate_allowed?/1`, the account
       in `list_accounts/1`, not a borrowed one), or for the person acting for
       the company in use (always: it is their own) → "This notification is for
       Owner. You're using Anna." with **Switch and open** — a POST with a
       CSRF token, which checks everything again — and **Stay**;
    3. **anything else** (a handle that is forged, altered or expired, or an
       account this browser does not hold) → one generic page that names no
       one: the route is never a way to learn who exists (codex, zai).

  A handle can also be the short id of a notification about work for a company
  (`PhoenixKit.Notifications.OpenLink`), which every channel, the bell and the
  inbox link to. Decided for the person behind the session, on both requests:

    1. acting for that company already → the record;
    2. linked to it → "This is for your work at Oak Works", with **Switch and
       open** (a POST: a link alone never changes who a person acts as, and mail
       scanners follow links) and **Stay**;
    3. the notification is for another account of this browser → the account
       switch above, then this page again;
    4. not signed in → the sign-in page, then back here, whatever the id;
    5. anything else → the generic page.

  Nothing is marked read here: the page it opens does that.
  """

  use PhoenixKitWeb, :controller
  use Phoenix.Component

  alias Phoenix.HTML.Safe
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Notifications.OpenLink
  alias PhoenixKit.Notifications.Push
  alias PhoenixKit.Notifications.Render
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Users.Auth, as: WebAuth
  alias PhoenixKitWeb.Users.MultiSession
  alias PhoenixKitWeb.Users.Session
  alias Plug.CSRFProtection

  @style """
  body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
         max-width: 28rem; margin: 4rem auto; padding: 0 1rem; line-height: 1.5; color: #1f2937; }
  .actions { display: flex; gap: .75rem; margin-top: 1.5rem; align-items: center; }
  button { font: inherit; padding: .5rem 1rem; border-radius: .5rem; border: 0;
           background: #2563eb; color: #fff; cursor: pointer; }
  a { color: #2563eb; }
  """

  def show(conn, %{"handle" => handle}) do
    conn = WebAuth.fetch_phoenix_kit_current_scope(conn, [])

    if OpenLink.id?(handle), do: show_company(conn, handle), else: show_push(conn, handle)
  end

  def show(conn, _params), do: generic(conn)

  defp show_push(conn, handle) do
    case Push.read_handle(handle) do
      {:ok, %{user_uuid: target} = opened} ->
        current = conn.assigns[:phoenix_kit_current_user]

        cond do
          match?(%User{uuid: ^target}, current) ->
            redirect(conn, to: destination(conn.assigns[:phoenix_kit_current_scope], opened))

          # Their own, clicked while they act for a company: that page decides.
          person_uuid(conn) == target and OpenLink.open_path?(opened.link) ->
            redirect(conn, to: opened.link)

          person = person_behind(conn, target) ->
            ask_account(conn, handle, %{user: person})

          entry = switchable(conn, &(&1 == target)) ->
            ask_account(conn, handle, entry)

          true ->
            generic(conn)
        end

      :error ->
        generic(conn)
    end
  end

  def switch(conn, %{"handle" => handle}) do
    conn = WebAuth.fetch_phoenix_kit_current_scope(conn, [])

    if OpenLink.id?(handle), do: switch_company(conn, handle), else: switch_push(conn, handle)
  end

  def switch(conn, _params), do: generic(conn)

  defp switch_push(conn, handle) do
    case Push.read_handle(handle) do
      {:ok, %{user_uuid: target} = opened} -> switch_to(conn, target, opened)
      :error -> generic(conn)
    end
  end

  # ── Work for a company ────────────────────────────────────────────────

  defp show_company(conn, id) do
    case decide(conn, id) do
      {:open, notification, user} ->
        redirect(conn, to: link(notification, user))

      {:enter, company, _notification} ->
        render_page(conn, :company, %{
          organization: company.name,
          current: account_label(conn.assigns.phoenix_kit_current_user),
          action: OpenLink.open_path(id),
          csrf_token: CSRFProtection.get_csrf_token()
        })

      {:leave, person_user, _notification} ->
        ask_account(conn, id, %{user: person_user})

      {:account, entry} ->
        ask_account(conn, id, entry)

      :sign_in ->
        redirect(conn, to: sign_in_path(conn))

      :generic ->
        generic(conn)
    end
  end

  defp switch_company(conn, id) do
    case decide(conn, id) do
      # Already acting for it (a second click, a switch in another tab).
      {:open, notification, user} ->
        redirect(conn, to: link(notification, user))

      {:enter, company, notification} ->
        enter(conn, company, notification)

      {:leave, _person_user, notification} ->
        leave(conn, &link(notification, &1))

      {:account, entry} ->
        case MultiSession.switch_to(conn, entry.ref) do
          {:ok, conn, _user} -> redirect(conn, to: OpenLink.open_path(id))
          _ -> generic(conn)
        end

      :sign_in ->
        redirect(conn, to: sign_in_path(conn))

      :generic ->
        generic(conn)
    end
  end

  defp enter(conn, company, notification) do
    current = conn.assigns[:phoenix_kit_current_user]

    case MultiSession.act_as_organization(conn, company.uuid) do
      {:ok, conn, user} ->
        in_user_locale(current, fn ->
          conn
          |> put_flash(
            :info,
            gettext("You are now acting as %{organization}.",
              organization: User.display_name(user)
            )
          )
          |> redirect(to: link(notification, current || user))
        end)

      {:error, reason} ->
        in_user_locale(current, fn ->
          render_page(conn, :refused, %{reason: Session.enter_refusal(reason)})
        end)
    end
  end

  # Back to the person, then to what `path` answers for them.
  defp leave(conn, path) do
    case MultiSession.leave_organization(conn) do
      {:ok, conn, user} -> redirect(conn, to: path.(user))
      _ -> generic(conn)
    end
  end

  # The person `target` when they are the one acting for the company in use:
  # their own notification, whether or not this site switches between accounts.
  defp person_behind(conn, target) do
    current = conn.assigns[:phoenix_kit_current_user]

    if current && current.uuid != target && person_uuid(conn) == target,
      do: Auth.get_user(target)
  end

  # Signed out is answered before the id is looked at, so it tells nothing
  # about which ids exist.
  defp decide(conn, id) do
    case {conn.assigns[:phoenix_kit_current_user], OpenLink.fetch(id)} do
      {nil, _} -> :sign_in
      {%User{} = current, {:ok, notification}} -> decide(conn, current, notification)
      _ -> :generic
    end
  end

  defp decide(conn, current, notification) do
    person = person_uuid(conn)
    organization = OpenLink.organization_uuid(notification, person)

    cond do
      organization == current.uuid ->
        {:open, notification, current}

      company = organization && OpenLink.company_for_uuid(organization, person) ->
        {:enter, company, notification}

      # One that names a company they no longer work for does not open.
      is_nil(organization) ->
        decide_personal(conn, current, notification)

      entry = switchable(conn, &reader?(notification, &1)) ->
        {:account, entry}

      true ->
        :generic
    end
  end

  defp decide_personal(conn, current, notification) do
    cond do
      notification.recipient_uuid == current.uuid ->
        {:open, notification, current}

      # A personal or staff notification opened while acting for a company:
      # switch back to the person rather than opening it under the company.
      user = person_behind(conn, notification.recipient_uuid) ->
        {:leave, user, notification}

      entry = switchable(conn, &reader?(notification, &1)) ->
        {:account, entry}

      true ->
        :generic
    end
  end

  defp reader?(notification, user_uuid) do
    case OpenLink.organization_uuid(notification, user_uuid) do
      nil -> notification.recipient_uuid == user_uuid
      org_uuid -> OpenLink.company_for_uuid(org_uuid, user_uuid) != nil
    end
  end

  # The record, or the notification default (`/admin`). Never `/`: that path
  # belongs to the host and may 404. A notice with no record still switches
  # when this URL was opened on purpose, then lands on the default page.
  defp link(notification, user) do
    locale = RecipientLocale.for_rendering(user)

    Render.render(notification, locale).link ||
      OpenLink.default_path(locale) ||
      Routes.path("/admin")
  end

  # Whose organizations this session may enter: the person acting, else the
  # account in use.
  defp person_uuid(conn) do
    Scope.acting_user_uuid(conn.assigns[:phoenix_kit_current_scope]) ||
      Scope.user_uuid(conn.assigns[:phoenix_kit_current_scope])
  end

  # ── Another account of this browser ───────────────────────────────────

  defp ask_account(conn, handle, entry) do
    current = conn.assigns[:phoenix_kit_current_user]

    render_page(conn, :switch, %{
      target: account_label(entry.user),
      current: current && account_label(current),
      action: Routes.path("/notifications/open/" <> handle, locale: :none),
      csrf_token: CSRFProtection.get_csrf_token()
    })
  end

  defp switch_to(conn, target, opened) do
    cond do
      # Already that account (a second click, a switch in another tab).
      match?(%User{uuid: ^target}, conn.assigns[:phoenix_kit_current_user]) ->
        redirect(conn, to: destination(conn.assigns[:phoenix_kit_current_scope], opened))

      person_behind(conn, target) ->
        leave(conn, &destination(Scope.for_user(&1), opened))

      entry = switchable(conn, &(&1 == target)) ->
        case MultiSession.switch_to(conn, entry.ref) do
          {:ok, conn, user} -> redirect(conn, to: destination(Scope.for_user(user), opened))
          _ -> generic(conn)
        end

      true ->
        generic(conn)
    end
  end

  # The account the notification is for (`target?` says so by its uuid), when
  # this browser holds it as one of its own (not borrowed) and may switch to
  # it; nil otherwise.
  defp switchable(conn, target?) do
    session = get_session(conn)

    if MultiSession.gate_allowed?(session) do
      session
      |> MultiSession.list_accounts()
      |> Enum.find(fn entry ->
        not entry.active? and (entry[:own?] == true or entry[:root?] == true) and
          target?.(entry.user.uuid)
      end)
    end
  rescue
    _ -> nil
  end

  # A summary opens the inbox for someone who may open it; anything else
  # opens the notification's own page (a path on this site only), else the
  # site's home. The inbox is a personal page: the admin area is the whole
  # gate (the same question its own mount asks), not the `notifications`
  # permission, which is the administrative all-users view.
  defp destination(scope, %{summary?: true} = opened) do
    if WebAuth.can_access_admin_view?(
         scope,
         PhoenixKitWeb.Live.Notifications.Inbox
       ) and PhoenixKit.Notifications.enabled?(),
       do: inbox_path(scope),
       else: opened.link || Routes.path("/")
  end

  defp destination(_scope, opened), do: opened.link || Routes.path("/")

  # In the recipient's language: the push-open request carries none, so the
  # redirect went to the default language's inbox. The full dialect when the
  # site serves it, else through the recipient's locale.
  defp inbox_path(%{user: %User{} = user}) do
    locale = RecipientLocale.for_rendering(user)

    if Languages.language_enabled?(locale),
      do: Routes.path("/admin/notifications", locale: locale),
      else:
        RecipientLocale.in_locale(locale, fn ->
          Routes.path("/admin/notifications")
        end)
  rescue
    _ -> Routes.path("/admin/notifications")
  end

  defp inbox_path(_scope), do: Routes.path("/admin/notifications")

  defp account_label(%User{} = user) do
    name = User.display_name(user)
    email = User.delivery_email(user)
    if is_binary(email) and name != email, do: "#{name} (#{email})", else: name
  end

  defp generic(conn) do
    render_page(conn, :generic, %{
      sign_in: sign_in_path(conn),
      home: Routes.path("/")
    })
  end

  # Back to this page once signed in. Not for someone who is: the sign-in page
  # sends them straight to `return_to`, which is here.
  defp sign_in_path(conn) do
    query =
      if conn.assigns[:phoenix_kit_current_user],
        do: "",
        else: Routes.return_to_query(conn.request_path)

    Routes.path("/users/log-in") <> query
  end

  defp render_page(conn, page, assigns) do
    in_user_locale(conn.assigns[:phoenix_kit_current_user], fn ->
      assigns =
        assigns
        |> Map.put_new(:home, Routes.path("/"))
        |> Map.merge(%{page: page, style: @style})

      # The page's CSP nonce is read from this connection, whatever the order of the host's plugs.
      conn = PhoenixKitWeb.CSP.put_nonces(conn)

      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-robots-tag", "noindex, nofollow")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> html(Safe.to_iodata(page(assigns)))
    end)
  end

  defp in_user_locale(%User{} = user, fun),
    do: RecipientLocale.in_locale(RecipientLocale.for_rendering(user), fun)

  defp in_user_locale(_user, fun), do: fun.()

  defp page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="robots" content="noindex, nofollow" />
        <title>{gettext("Notification")}</title>
        <style nonce={PhoenixKitWeb.CSP.nonce(:style)}>
          <%= Phoenix.HTML.raw(@style) %>
        </style>
      </head>
      <body>
        <%= if @page == :company do %>
          <h1>{gettext("This is for your work at %{organization}", organization: @organization)}</h1>
          <p>
            {gettext("You're using %{current}.", current: @current)}
            {gettext(
              "Opening it switches you to %{organization} on this site, in your other tabs too, until you switch back.",
              organization: @organization
            )}
          </p>
          <.switch_form action={@action} csrf_token={@csrf_token} home={@home} />
        <% end %>
        <%= if @page == :switch do %>
          <h1>{gettext("This notification is for another account")}</h1>
          <p>
            {gettext("It is for %{target}.", target: @target)}
            <span :if={@current}>{gettext("You're using %{current}.", current: @current)}</span>
          </p>
          <.switch_form action={@action} csrf_token={@csrf_token} home={@home} />
        <% end %>
        <%= if @page == :refused do %>
          <h1>{gettext("This notification can't be opened here")}</h1>
          <p>{@reason}</p>
          <div class="actions">
            <a href={@home}>{gettext("Home")}</a>
          </div>
        <% end %>
        <%= if @page == :generic do %>
          <h1>{gettext("This notification can't be opened here")}</h1>
          <p>
            {gettext(
              "It may be for another account, or it is too old. Sign in with the account it is for to see it."
            )}
          </p>
          <div class="actions">
            <a href={@sign_in}>{gettext("Sign in")}</a>
            <a href={@home}>{gettext("Home")}</a>
          </div>
        <% end %>
      </body>
    </html>
    """
  end

  defp switch_form(assigns) do
    ~H"""
    <form method="post" action={@action}>
      <input type="hidden" name="_csrf_token" value={@csrf_token} />
      <div class="actions">
        <button type="submit">{gettext("Switch and open")}</button>
        <a href={@home}>{gettext("Stay")}</a>
      </div>
    </form>
    """
  end
end
