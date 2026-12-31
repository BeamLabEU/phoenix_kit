defmodule PhoenixKit.Notifications.OpenLink do
  @moduledoc """
  The link of a notification about work done for a company.

  A person who acts for an organization (`PhoenixKit.Users.OrganizationManagers`)
  gets notifications on their own account, but the record belongs to the
  organization, and opens only while they act for it. Such a notification links
  to `<prefix>/notifications/open/<id>` instead of the record: whoever already
  acts for the organization lands on the record at once, anyone else linked to it
  is asked first ("Switch and open", `PhoenixKitWeb.PushOpenController`).

  ## Which organization a notification is for

  Core cannot tell from the record. It asks, for each person:

    1. the handler of the activity's `resource_type`
       (`PhoenixKit.ResourceLinks.handlers/0`), when it exports

           def notification_organization(resource_uuid, opts)

       which answers the organization's uuid, or `nil` for a person who opens the
       record as themselves (the site's own staff). `opts` holds `:user_uuid` (the
       person) and `:resource_type` (one module may handle several);
    2. otherwise `"notification_organization_uuid"` in the metadata of the activity,
       or of a standalone notification.

  A handler that raises, exits or throws is logged and treated as no handler:
  the metadata of point 2 decides, and the plain link when it names none. A
  handler that answers `nil` means personal, and the metadata is not asked.

  Either answer counts only while that person may act for that organization
  (`company_for/2`); without it the notification keeps its plain link. It is asked
  when the notification is sent or clicked, and again when the link is opened.

  The id names the activity (or the standalone notification) and nothing else, so
  the link is short enough for a text message, does not expire, and gives nobody
  access: the page decides from the browser's own session, and the record's page
  still checks who may read it.
  """

  require Logger

  alias PhoenixKit.Activity
  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Config
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Notifications.Render
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.ResourceLinks
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.ManagedOrganizations.Sessions, as: OrganizationSessions
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes

  @organization_key "notification_organization_uuid"
  @path "/notifications/open/"

  @type company :: %{uuid: String.t(), name: String.t() | nil}

  @doc """
  The local path that opens `notification` for `user_uuid`: `link` itself, or the
  page that switches to the organization first. `nil` without a link.
  """
  @spec path(Notification.t(), String.t() | nil, String.t() | nil) :: String.t() | nil
  def path(_notification, nil, _user_uuid), do: nil

  def path(%Notification{} = notification, link, user_uuid) do
    with id when is_binary(id) <- id(notification),
         %{} <- company_for(notification, user_uuid) do
      open_path(id)
    else
      _ -> link
    end
  end

  @doc """
  Where a notification with no link of its own opens, from the
  `notification_default_link` setting.

  Defaults to `/admin`: that page exists on every install and admits every
  signed-in visitor. A blank value is `nil` (the click stays put). A saved
  `/dashboard` is `nil` when the user dashboard is compiled out, because that
  route then 404s. Built through `Routes.path/2`, so it carries the URL prefix
  and `locale`.

  This is not a record link. `path/3` must not be given it: a company notice
  with no record would switch accounts and then have nowhere to open.
  """
  @spec default_path(String.t() | nil) :: String.t() | nil
  def default_path(locale) do
    case Settings.get_setting_cached("notification_default_link", "/admin")
         |> to_string()
         |> String.trim() do
      "" ->
        nil

      "/dashboard" ->
        if Config.user_dashboard_enabled?(),
          do: Routes.path("/dashboard", locale: locale),
          else: nil

      "/" <> _ = path ->
        Routes.path(path, locale: locale)

      _ ->
        nil
    end
  end

  @doc """
  The full address that opens `notification` for `user`, for a mail a host writes
  itself (a type's `email` function). `nil` when the notification has no link.
  """
  @spec url(Notification.t(), Auth.User.t()) :: String.t() | nil
  def url(%Notification{} = notification, %Auth.User{} = user) do
    link = Render.render(notification, RecipientLocale.for_rendering(user)).link

    with path when is_binary(path) <- path(notification, link, user.uuid),
         true <- Routes.local_path?(path) do
      Routes.base_url() <> path
    else
      _ -> nil
    end
  end

  @doc "The path of the page for an id (`id/1`)."
  @spec open_path(String.t()) :: String.t()
  def open_path(id), do: Routes.path(@path <> id, locale: :none)

  @doc "Whether a local path is one of these links."
  @spec open_path?(term()) :: boolean()
  def open_path?(path) when is_binary(path) do
    prefix = open_path("")

    String.starts_with?(path, prefix) and
      path |> String.replace_prefix(prefix, "") |> id?()
  end

  def open_path?(_path), do: false

  @doc "Whether a value from the URL has the shape of an id (`id/1`)."
  @spec id?(term()) :: boolean()
  def id?(id), do: is_binary(id) and id =~ ~r/\A[an][A-Za-z0-9_-]{22}\z/

  @doc """
  The id of a notification in a link: `a` and its activity, or `n` and the
  standalone notification itself. `nil` for one that was never stored.
  """
  @spec id(Notification.t()) :: String.t() | nil
  def id(%Notification{activity: %Entry{uuid: uuid}}), do: encode("a", uuid)
  def id(%Notification{uuid: uuid}), do: encode("n", uuid)

  defp encode(kind, uuid) do
    case Ecto.UUID.dump(uuid) do
      {:ok, raw} -> kind <> Base.url_encode64(raw, padding: false)
      :error -> nil
    end
  end

  @doc """
  The notification an id names: `{:ok, notification}` or `:error`. One made from
  an activity has the person the activity is about as its recipient; it may have
  gone to others as well.
  """
  @spec fetch(term()) :: {:ok, Notification.t()} | :error
  def fetch(<<kind::binary-size(1), encoded::binary>> = id) do
    with true <- id?(id),
         {:ok, raw} <- Base.url_decode64(encoded, padding: false),
         {:ok, uuid} <- Ecto.UUID.load(raw),
         %Notification{} = notification <- load(kind, uuid) do
      {:ok, notification}
    else
      _ -> :error
    end
  end

  def fetch(_id), do: :error

  defp load("a", uuid) do
    with %Entry{} = entry <- Activity.get_entry(uuid) do
      %Notification{
        activity: entry,
        activity_uuid: entry.uuid,
        recipient_uuid: entry.target_uuid,
        metadata: entry.metadata || %{}
      }
    end
  end

  defp load("n", uuid) do
    with %Notification{} = notification <- RepoHelper.repo().get(Notification, uuid),
         do: RepoHelper.repo().preload(notification, activity: [:actor])
  end

  @doc """
  The organization `user_uuid` has to act for to open `notification`, or `nil`:
  the notification is for none, or this person may not act for it.
  """
  @spec company_for(Notification.t(), String.t() | nil) :: company() | nil
  def company_for(%Notification{} = notification, user_uuid) when is_binary(user_uuid) do
    case organization_uuid(notification, user_uuid) do
      uuid when is_binary(uuid) -> company_for_uuid(uuid, user_uuid)
      _ -> nil
    end
  end

  def company_for(_notification, _user_uuid), do: nil

  @doc false
  @spec company_for_uuid(String.t() | nil, String.t() | nil) :: company() | nil
  def company_for_uuid(org_uuid, user_uuid)
      when is_binary(org_uuid) and is_binary(user_uuid) do
    if Auth.organization_accounts_enabled?() do
      user_uuid |> OrganizationSessions.list_for() |> Enum.find(&(&1.uuid == org_uuid))
    end
  end

  def company_for_uuid(_org_uuid, _user_uuid), do: nil

  @doc """
  The organization `notification` names for `user_uuid`, whether or not they may
  act for it; `nil` for none. See "Which organization a notification is for".
  """
  @spec organization_uuid(Notification.t(), String.t()) :: String.t() | nil
  def organization_uuid(%Notification{} = notification, user_uuid) do
    named =
      case handler(notification) do
        {mod, type, uuid} ->
          case ask(mod, type, uuid, user_uuid) do
            {:ok, value} -> value
            # A handler that fails is asked as no handler: the metadata.
            :failed -> stored(notification)
          end

        nil ->
          stored(notification)
      end

    case Ecto.UUID.cast(named) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp handler(%Notification{activity: %Entry{resource_type: type, resource_uuid: uuid}})
       when is_binary(type) and is_binary(uuid) do
    mod = Map.get(ResourceLinks.handlers(), type)

    if is_atom(mod) and not is_nil(mod) and Code.ensure_loaded?(mod) and
         function_exported?(mod, :notification_organization, 2),
       do: {mod, type, uuid}
  end

  defp handler(_notification), do: nil

  # A handler that fails leaves the metadata of the activity (or the plain link
  # when it names none), not a "personal" answer its author never gave. Logged
  # by the failure's class only: the message can quote what was read.
  defp ask(mod, type, uuid, user_uuid) do
    {:ok, mod.notification_organization(uuid, user_uuid: user_uuid, resource_type: type)}
  rescue
    e -> ask_failed(mod, inspect(e.__struct__))
  catch
    kind, _reason -> ask_failed(mod, to_string(kind))
  end

  defp ask_failed(mod, what) do
    Logger.warning(
      "[Notifications.OpenLink] #{inspect(mod)}.notification_organization/2 failed, " <>
        "the stored metadata or the plain link is used: #{what}"
    )

    :failed
  end

  defp stored(%Notification{activity: %Entry{metadata: %{} = meta}}), do: meta[@organization_key]
  defp stored(%Notification{metadata: %{} = meta}), do: meta[@organization_key]
  defp stored(_notification), do: nil
end
