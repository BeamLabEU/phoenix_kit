defmodule PhoenixKit.Integrations.Watchers do
  @moduledoc """
  Who is told when a website connection stops working, and the telling.

  A token refresh runs in the background with nobody to report to, so a
  broken connection used to be visible only to whoever opened the settings
  page. `notify_broken/3` posts an in-app notification of the type
  `"integrations"` to each watcher, in that watcher's language.

  Only connections made by signing in to an account (OAuth) are watched, and
  nothing checks them on a schedule: the refusal is met by the first request
  that runs into it.

  Only a refusal that will not pass by itself is told (`definitive?/1`), and
  once until the connection works again: its stored data keeps `alert_sent_at`
  from then on (`untold?/1`), whatever marked it as in error before or after.
  It is not kept when no notification came of the telling.

  The watchers are the `integration_alert_watchers` setting
  (`%{"uuids" => [...]}`), chosen on the integrations settings page. Nobody
  chosen — or nobody of the chosen left active — means every active Owner. A
  watcher who switched the type off is not told.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  require Logger

  alias PhoenixKit.Integrations.Providers
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.RepoHelper
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Utils.RecipientLocale
  alias PhoenixKit.Utils.Routes

  # Stored without a settings `module`: rows of the module "integrations" are
  # connections, and are read, re-encrypted and deleted as such.
  @key "integration_alert_watchers"
  @type_key "integrations"
  @icon "hero-exclamation-triangle"
  @permission "integrations_system"

  @doc "The chosen watchers' uuids. Empty when nobody is chosen."
  @spec chosen() :: [String.t()]
  def chosen, do: @key |> Settings.get_json_setting() |> stored_uuids()

  @doc """
  Chooses the watchers: user uuids, repeats dropped; an empty list means every
  Owner. Anything that is not a uuid is `{:error, :invalid_uuid}` and nothing
  is written. The caller checks who may do this. `opts` are the settings
  history's (`actor_uuid:`, `source:`).
  """
  @spec put([String.t()], keyword()) ::
          {:ok, term()} | {:error, :invalid_uuid | Ecto.Changeset.t()}
  def put(uuids, opts \\ []) when is_list(uuids) do
    cast = Enum.map(uuids, &Ecto.UUID.cast/1)

    if Enum.all?(cast, &match?({:ok, _}, &1)) do
      write(cast |> Enum.map(&elem(&1, 1)) |> Enum.uniq(), opts)
    else
      {:error, :invalid_uuid}
    end
  end

  @doc """
  Takes `user_uuid` out of the chosen watchers, under the setting's row lock so
  a concurrent change of the list is not lost. `{:ok, :unchanged}` when it was
  not chosen.
  """
  @spec remove(String.t()) :: {:ok, term()} | {:error, term()}
  def remove(user_uuid) when is_binary(user_uuid) do
    repo = RepoHelper.repo()

    repo.transaction(fn ->
      stored = History.lock_current(@key)
      uuids = stored_uuids(stored && stored.value_json)

      if user_uuid in uuids do
        case write(List.delete(uuids, user_uuid), []) do
          {:ok, setting} -> setting
          {:error, changeset} -> repo.rollback(changeset)
        end
      else
        :unchanged
      end
    end)
  end

  @doc "The users who are told: `chosen_recipients/0`, else every active Owner."
  @spec recipients() :: [Auth.User.t()]
  def recipients do
    case chosen_recipients() do
      [] -> Enum.filter(owners(), & &1.is_active)
      users -> users
    end
  end

  @doc """
  The chosen watchers who are told: those still active and still an Owner or
  a holder of `integrations_system`. Someone who lost both since they were
  chosen could not open the connection the notice links to, so they are
  passed over as an inactive one is.
  """
  @spec chosen_recipients() :: [Auth.User.t()]
  def chosen_recipients do
    case chosen() do
      [] ->
        []

      chosen ->
        allowed =
          MapSet.new(
            Enum.map(owners(), & &1.uuid) ++ Permissions.users_with_permission(@permission)
          )

        chosen
        |> Auth.get_users_by_uuids()
        |> Enum.filter(&(&1.is_active and MapSet.member?(allowed, &1.uuid)))
    end
  end

  @doc """
  The users who may be chosen, by email: the active Owners and holders of
  `integrations_system` (they can open the connection the notice links to),
  and whoever is chosen now, so that they can be unticked.
  """
  @spec candidates() :: [Auth.User.t()]
  def candidates do
    chosen = chosen()
    holders = Enum.map(owners(), & &1.uuid) ++ Permissions.users_with_permission(@permission)

    (holders ++ chosen)
    |> Enum.uniq()
    |> Auth.get_users_by_uuids()
    |> Enum.filter(&(&1.is_active or &1.uuid in chosen))
    |> Enum.sort_by(&{Auth.User.delivery_email(&1), &1.uuid})
  end

  @doc """
  Whether a failed token refresh is final: the provider refused the refresh
  token (400 or 401, which is how `invalid_grant` and its like arrive) or
  there is none to send. A network error, a 5xx or a 429 may pass by itself,
  and so is anything not listed here.
  """
  @spec definitive?(term()) :: boolean()
  def definitive?({:refresh_failed, status}), do: status in [400, 401]
  def definitive?(:no_refresh_token), do: true
  def definitive?(_reason), do: false

  @doc """
  Whether a final refusal on a connection with this stored data is news: the
  watchers were not told since it last worked (`alert_sent_at`), and it has
  worked since it was last disconnected (`connected_at`, or a token it still
  holds). A disconnected or never connected one had nothing to stop.
  """
  @spec untold?(map()) :: boolean()
  def untold?(%{"alert_sent_at" => at}) when is_binary(at), do: false
  def untold?(data), do: worked?(data)

  @doc false
  # Signed in at some point since the last disconnect.
  def worked?(data), do: Enum.any?(["connected_at", "access_token"], &filled?(data[&1]))

  defp filled?(value), do: is_binary(value) and value != ""

  @doc """
  Tells the watchers that the connection `uuid` stopped working, and answers how
  many notifications came of it: 0 with notifications off, every watcher muted
  or nobody to tell. A watcher the telling fails for is logged and not counted;
  the others are still told. Never raises: it runs on the token refresh path,
  which a notification must not affect.
  """
  @spec notify_broken(String.t(), String.t(), String.t() | nil) :: non_neg_integer()
  def notify_broken(uuid, provider_key, name) do
    Enum.count(recipients(), &told?(&1, uuid, provider_key, name))
  rescue
    error ->
      log_failure("the watchers", inspect(error.__struct__))
      0
  catch
    kind, _reason ->
      log_failure("the watchers", to_string(kind))
      0
  end

  @doc false
  # The notice's text in the locale in force: the connection by its name, else
  # by its provider's. Nothing else about the failure goes into it.
  def message(provider_key, name) do
    gettext("The connection “%{name}” stopped working. Connect it again.",
      name: connection_label(provider_key, name)
    )
  end

  # An unnamed connection is stored as "default".
  defp connection_label(_provider_key, name) when name not in [nil, "", "default"], do: name

  defp connection_label(provider_key, _name) do
    case Providers.get(provider_key) do
      %{name: provider_name} -> provider_name
      nil -> provider_key
    end
  end

  # Guarded one by one: a failure for one watcher must not cost the rest theirs.
  defp told?(user, uuid, provider_key, name) do
    match?({:ok, %Notification{}}, tell(user, uuid, provider_key, name))
  rescue
    error ->
      log_failure("a watcher", inspect(error.__struct__))
      false
  catch
    kind, _reason ->
      log_failure("a watcher", to_string(kind))
      false
  end

  # The refresh runs in a process with no locale of the reader's, so each
  # watcher's text and link are made in their own.
  defp tell(user, uuid, provider_key, name) do
    locale = RecipientLocale.for_rendering(user)

    RecipientLocale.in_locale(locale, fn ->
      Notifications.create(%{
        recipient_uuid: user.uuid,
        type: @type_key,
        text: message(provider_key, name),
        icon: @icon,
        link: Routes.path("/admin/settings/integrations/#{uuid}", locale: locale)
      })
    end)
  end

  defp owners, do: Roles.users_with_role("Owner")

  defp write(uuids, opts), do: Settings.update_json_setting(@key, %{"uuids" => uuids}, opts)

  # A value that is not the shape `put/2` writes reads as nobody chosen.
  defp stored_uuids(%{"uuids" => uuids}) when is_list(uuids),
    do: Enum.filter(uuids, &match?({:ok, _}, Ecto.UUID.cast(&1)))

  defp stored_uuids(_value), do: []

  # The class of the failure only: its message may name a person or the row.
  defp log_failure(whom, class) do
    Logger.warning("[Integrations.Watchers] #{whom} could not be told (#{class})")
  end
end
