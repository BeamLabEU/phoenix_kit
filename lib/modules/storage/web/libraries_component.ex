defmodule PhoenixKitWeb.Live.Modules.Storage.LibrariesComponent do
  @moduledoc """
  The Libraries tab of Settings → Media: the system storage libraries
  (`PhoenixKit.Modules.Storage.Libraries`) at a glance, and creating them.

  A library is a short row: its name (a link to its own page,
  `LibraryPage`, where it is renamed, deleted, its files and sync are
  watched and its history read), what it holds, where its files are kept and
  how it is syncing. The media page itself only switches between libraries
  (and only once there are two); managing them lives here, next to the buckets
  their files are stored in.

  Where a library keeps its files (its **storage profile**) and which
  renditions its uploads get (its **rendition profile**, `VariantSet`), V205, are
  chosen **once, when it is created**, and shown read-only afterwards: moving a library to another
  profile is a bulk move of its files, so it is not a dropdown. To move where
  the files of every library on a profile live, change the profile's buckets
  (Storage profiles tab). The choice is offered only when there is something to
  choose between.

  ## User libraries (V203)

  A second card turns user libraries on for the install
  (`storage_user_libraries_enabled`, off by default), whether they may keep a
  library on their own bucket (`storage_user_buckets_enabled`, off by
  default), sets how many each
  user may own (`storage_user_library_limit`), how much of the site's storage
  each may use (`storage_user_quota_mb`, see `Storage.Quotas`) and how long a
  private file URL stays valid (`storage_private_url_window_hours`), and lists every
  user library as **metadata only**: owner, members, files, size and trash
  state. Their files are the users' own. Opening one goes through
  `/admin/libraries/<uuid>`, which admits only an Owner or Admin and writes
  every opening to the audit log.
  """
  use PhoenixKitWeb, :live_component

  alias PhoenixKit.Modules.Storage.{
    Libraries,
    LibraryState,
    Profiles,
    Quotas,
    VariantSets
  }

  alias PhoenixKit.Modules.Storage.Libraries.Preferences
  alias PhoenixKit.Modules.Storage.URLSigner
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Utils.Format
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Components.LibraryPreferences
  alias PhoenixKitWeb.Live.Modules.Storage.LibrarySync

  import PhoenixKitWeb.Components.Core.Input, only: [input: 1, translate_error: 1]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       creating: false,
       rows: nil,
       scope: nil,
       sync: %{},
       active: false,
       preferences_uuid: nil
     )}
  end

  @impl true
  # `reload_sync` comes from the settings page when a reconcile run moves.
  def update(%{reload_sync: true}, socket) do
    {:ok, if(socket.assigns.rows, do: load_sync(socket), else: socket)}
  end

  def update(%{reload_preferences: true}, socket), do: {:ok, load(socket)}

  def update(assigns, socket) do
    was_active = socket.assigns.active
    socket = assign(socket, assigns)

    if is_nil(socket.assigns.rows) or (socket.assigns.active and not was_active),
      do: {:ok, load(socket)},
      else: {:ok, socket}
  end

  @impl true
  def handle_event("preferences", %{"uuid" => uuid}, socket) do
    library = Libraries.get_library(uuid)

    if Preferences.can_manage?(
         socket.assigns.scope,
         library
       ),
       do: {:noreply, assign(socket, :preferences_uuid, uuid)},
       else: {:noreply, socket}
  end

  def handle_event("close_preferences", _params, socket),
    do: {:noreply, assign(socket, :preferences_uuid, nil)}

  def handle_event("new", _params, socket) do
    {:noreply, socket |> load_choices() |> assign(:creating, true)}
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, :creating, false)}
  end

  def handle_event("create", %{"name" => name} = params, socket) do
    attrs = %{
      name: name,
      storage_profile_uuid: params["profile"],
      variant_set_uuid: params["set"]
    }

    case Libraries.create_system_library(attrs, actor(socket)) do
      {:ok, library} ->
        {:noreply,
         socket
         |> assign(:creating, false)
         |> load()
         |> flash(:info, gettext("Library \"%{name}\" created", name: library.name))}

      {:error, changeset} ->
        {:noreply, flash(socket, :error, error_message(changeset))}
    end
  end

  # Check now / Pause / Resume on a library's sync. The permission check is the
  # Jobs context's; the buttons are only shown to those who pass it, and a
  # hand-made event is refused all the same.
  def handle_event("sync", %{"action" => action, "uuid" => uuid}, socket) do
    with %{} = library <- find(socket, uuid),
         {:ok, _} <-
           LibrarySync.run(
             action,
             library.uuid,
             socket.assigns.sync[to_string(library.uuid)],
             socket.assigns.scope
           ) do
      {:noreply, load_sync(socket)}
    else
      nil ->
        {:noreply, socket}

      {:error, reason} ->
        {:noreply, socket |> load_sync() |> flash(:error, LibrarySync.error_message(reason))}
    end
  end

  # Take a public library offline (it answers as private) or bring it back. Only
  # an Owner or Admin, which `Libraries` checks again.
  def handle_event("suspend", %{"uuid" => uuid, "action" => action}, socket)
      when action in ~w(suspend unsuspend) do
    with %{library: library} <- Enum.find(socket.assigns.user_rows, &(&1.library.uuid == uuid)),
         {:ok, _} <- toggle_suspension(action, socket.assigns.scope, library) do
      {:noreply, socket |> load() |> flash(:info, suspension_message(action))}
    else
      _ -> {:noreply, flash(socket, :error, gettext("The library could not be changed"))}
    end
  end

  def handle_event("save_user_libraries", %{"user_libraries" => params}, socket) do
    enabled? = params["enabled"] == "true"
    buckets? = params["own_buckets"] == "true"

    limit =
      case Integer.parse(to_string(params["limit"])) do
        {n, ""} when n >= 0 and n <= 1000 -> n
        _ -> Libraries.user_library_limit()
      end

    hours =
      case Integer.parse(to_string(params["window_hours"])) do
        {n, ""} when n >= 1 and n <= 720 -> n
        _ -> div(URLSigner.private_url_window_seconds(), 3600)
      end

    quota = quota_setting(String.trim(to_string(params["quota_mb"])))

    opts = actor(socket) ++ [source: "settings"]

    with {:ok, _} <-
           Settings.update_boolean_setting("storage_user_libraries_enabled", enabled?, opts),
         {:ok, _} <-
           Settings.update_boolean_setting("storage_user_buckets_enabled", buckets?, opts),
         {:ok, _} <- Settings.update_setting("storage_user_library_limit", to_string(limit), opts),
         {:ok, _} <-
           Settings.update_setting("storage_private_url_window_hours", to_string(hours), opts),
         {:ok, _} <- Settings.update_setting(Quotas.setting_key(), quota, opts) do
      {:noreply, socket |> load() |> flash(:info, gettext("User library settings saved"))}
    else
      _ -> {:noreply, flash(socket, :error, gettext("User library settings could not be saved"))}
    end
  end

  # Blank or 0 is no limit, stored as "0" (a setting cannot be empty). A number field
  # also lets "1e3" through, and a slip like that keeps the limit there is.
  defp quota_setting(""), do: "0"

  defp quota_setting(text) do
    case Integer.parse(text) do
      {mb, ""} when mb >= 0 -> to_string(mb)
      _ -> to_string(Quotas.site_limit_mb() || 0)
    end
  end

  defp toggle_suspension("suspend", scope, library), do: Libraries.suspend_library(scope, library)

  defp toggle_suspension("unsuspend", scope, library),
    do: Libraries.unsuspend_library(scope, library)

  defp suspension_message("suspend"), do: gettext("The library is suspended")
  defp suspension_message("unsuspend"), do: gettext("The library is back online")

  # Who is acting, for the history (`Storage.Audit`).
  defp actor(socket), do: PhoenixKitWeb.Actor.opts(socket.assigns.scope)

  defp find(socket, uuid) do
    Enum.find_value(socket.assigns.rows, fn %{library: library} ->
      if library.uuid == uuid, do: library
    end)
  end

  # The state of every library's sync (three queries however many libraries).
  defp load_sync(socket) do
    uuids = Enum.map(socket.assigns.rows, fn %{library: library} -> library.uuid end)
    assign(socket, :sync, LibraryState.for_libraries(uuids))
  end

  defp load(socket) do
    socket
    |> assign(:rows, Libraries.list_system_libraries_with_stats())
    |> load_sync()
    |> assign(:user_rows, Libraries.list_user_libraries_for_admin())
    |> assign(:user_libraries_enabled, Libraries.user_libraries_enabled?())
    |> assign(:user_buckets_enabled, Libraries.user_buckets_enabled?())
    |> assign(:user_library_limit, Libraries.user_library_limit())
    |> assign(:window_hours, div(URLSigner.private_url_window_seconds(), 3600))
    |> assign(:quota_mb, Quotas.site_limit_mb())
    |> load_choices()
  end

  defp load_choices(socket) do
    profiles = Profiles.list_profiles()
    sets = VariantSets.list_variant_sets()

    assign(socket,
      profiles: profiles,
      variant_sets: sets,
      profile_names: Map.new(profiles, &{&1.uuid, &1.name}),
      variant_set_names: Map.new(sets, &{&1.uuid, &1.name})
    )
  end

  # A component's own `put_flash` reaches the page only when it also
  # navigates, which this tab does not: the settings page puts it
  # (`handle_info({LibrariesComponent, {:flash, …}})`).
  defp flash(socket, kind, message) do
    send(self(), {__MODULE__, {:flash, kind, message}})
    socket
  end

  defp error_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&translate_error/1)
    |> Enum.flat_map(fn {field, messages} ->
      Enum.map(messages, &"#{field_label(field)}: #{&1}")
    end)
    |> Enum.join("; ")
  end

  defp field_label(:storage_profile_uuid), do: gettext("Storage profile")
  defp field_label(:variant_set_uuid), do: gettext("Rendition profile")
  defp field_label(_field), do: gettext("Library name")

  # Where a library keeps its files and which sizes it gets: names only, and
  # nothing to choose when there is only the Default of each.
  defp storage_text(library, profile_names, set_names) do
    profile_uuid = Profiles.profile_uuid_for(library)
    set_uuid = VariantSets.set_uuid_for(library)

    gettext("%{profile} · %{set}",
      profile: Map.get(profile_names, profile_uuid, to_string(profile_uuid)),
      set: Map.get(set_names, set_uuid, to_string(set_uuid))
    )
  end

  defp choice?(profiles, sets), do: length(profiles) > 1 or length(sets) > 1

  # Where a user library keeps its files, for the admin's list. The bucket's
  # name and provider only: never its connection, keys or endpoint.
  defp storage_label(nil), do: gettext("Site storage")

  defp storage_label(%{mode: :only, bucket: bucket}),
    do: gettext("Own %{provider} bucket", provider: String.upcase(bucket.provider))

  defp storage_label(%{mode: :backup, bucket: bucket}),
    do: gettext("Site storage + own %{provider} backup", provider: String.upcase(bucket.provider))

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.modal
        :if={@preferences_uuid}
        id={"#{@id}-preferences"}
        show
        on_close="close_preferences"
        phx-target={@myself}
        max_width="3xl"
      >
        <:title>{gettext("Library settings")}</:title>
        <.live_component
          module={PhoenixKitWeb.Live.Components.LibraryPreferences}
          id={"#{@id}-preferences-#{@preferences_uuid}"}
          library_uuid={@preferences_uuid}
          scope={@scope}
          notify={%{module: __MODULE__, id: @id}}
        />
        <:actions>
          <button
            type="button"
            class="btn btn-ghost"
            phx-click="close_preferences"
            phx-target={@myself}
          >{gettext("Close")}</button>
        </:actions>
      </.modal>

      <div id={"#{@id}-system"} class="card bg-base-100 shadow-xl mb-6 mt-6">
        <div class="card-body">
          <div class="flex flex-wrap justify-between items-center gap-2 mb-2">
            <h2 class="card-title text-lg">
              <.icon name="hero-rectangle-stack" class="w-6 h-6 mr-2" /> {gettext("Libraries")}
            </h2>
            <button
              :if={not @creating}
              type="button"
              class="btn btn-primary"
              phx-click="new"
              phx-target={@myself}
            >
              <.icon name="hero-plus" class="w-4 h-4 mr-1" /> {gettext("New library")}
            </button>
          </div>

          <p class="text-sm text-base-content/70 mb-4">
            {gettext(
              "A library is a separate space in Media with its own folders. Everything uploaded so far is in the default library. The Media page shows a library switcher once there are two or more. Open a library to rename it or see where its files are."
            )}
          </p>

          <form
            :if={@creating}
            id={"#{@id}-new"}
            phx-submit="create"
            phx-target={@myself}
            class="flex flex-wrap items-end gap-2 mb-4"
          >
            <.input
              name="name"
              id={"#{@id}-new-name"}
              label={gettext("Library name")}
              value=""
              class="input-sm w-64"
              placeholder={gettext("Library name")}
              maxlength="255"
              required
              autofocus
            />
            <.select
              :if={choice?(@profiles, @variant_sets)}
              name="profile"
              id={"#{@id}-new-profile"}
              label={gettext("Storage profile")}
              options={Enum.map(@profiles, &{&1.name, &1.uuid})}
              value={Profiles.default_uuid()}
              class="select-sm"
              title={
                gettext(
                  "Which buckets keep this library's files. Chosen now; it does not change afterwards."
                )
              }
            />
            <.select
              :if={choice?(@profiles, @variant_sets)}
              name="set"
              id={"#{@id}-new-set"}
              label={gettext("Rendition profile")}
              options={Enum.map(@variant_sets, &{&1.name, &1.uuid})}
              value={VariantSets.default_uuid()}
              class="select-sm"
              title={
                gettext(
                  "Which renditions its uploads get: smaller copies such as thumbnails and video resolutions. Chosen now; it does not change afterwards."
                )
              }
            />
            <button type="button" class="btn btn-sm btn-ghost" phx-click="cancel" phx-target={@myself}>
              {gettext("Cancel")}
            </button>
            <button type="submit" class="btn btn-sm btn-primary">{gettext("Create")}</button>
          </form>

          <div class="overflow-x-auto">
            <table class="table table-zebra">
              <thead>
                <tr>
                  <th>{gettext("Name")}</th>
                  <th class="text-right">{gettext("Files")}</th>
                  <th class="text-right">{gettext("Size")}</th>
                  <th>{gettext("Storage")}</th>
                  <th>{gettext("Sync")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={%{library: library} = row <- @rows} id={"#{@id}-#{library.uuid}"}>
                  <td>
                    <.link
                      navigate={Routes.path("/admin/settings/media/libraries/#{library.uuid}")}
                      class="link link-hover font-medium"
                    >
                      {library.name}
                    </.link>
                    <span :if={library.is_default} class="badge badge-sm badge-ghost ml-2">
                      {gettext("Default")}
                    </span>
                  </td>
                  <td class="text-right tabular-nums">{row.files}</td>
                  <td class="text-right tabular-nums whitespace-nowrap">{Format.bytes(row.bytes)}</td>
                  <td class="text-sm">{storage_text(library, @profile_names, @variant_set_names)}</td>
                  <td id={"#{@id}-sync-#{library.uuid}"}>
                    <LibrarySync.sync_cell
                      state={@sync[to_string(library.uuid)]}
                      uuid={library.uuid}
                      scope={@scope}
                      target={@myself}
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <div id={"#{@id}-user"} class="card bg-base-100 shadow-xl mb-6">
        <div class="card-body">
          <h2 class="card-title text-lg">
            <.icon name="hero-users" class="w-6 h-6 mr-2" /> {gettext("User libraries")}
          </h2>
          <p class="text-sm text-base-content/70 mb-2">
            {gettext(
              "Users with the Storage permission can keep libraries of their own, private to them and the members they add. Their files are served only through links that expire."
            )}
          </p>

          <form
            id={"#{@id}-user-settings"}
            phx-submit="save_user_libraries"
            phx-target={@myself}
            class="flex flex-wrap items-end gap-4 mb-4"
          >
            <label class="label cursor-pointer gap-2">
              <input type="hidden" name="user_libraries[enabled]" value="false" />
              <input
                type="checkbox"
                name="user_libraries[enabled]"
                value="true"
                checked={@user_libraries_enabled}
                class="toggle toggle-primary"
              />
              <span class="label-text">{gettext("Allow user libraries")}</span>
            </label>
            <label
              class="label cursor-pointer gap-2"
              title={
                gettext(
                  "Users who also hold the Storage own-storage and Integrations permissions may keep a library on their own S3-compatible bucket. Their files then live outside the site's storage."
                )
              }
            >
              <input type="hidden" name="user_libraries[own_buckets]" value="false" />
              <input
                type="checkbox"
                name="user_libraries[own_buckets]"
                value="true"
                checked={@user_buckets_enabled}
                class="toggle toggle-primary"
              />
              <span class="label-text">{gettext("Allow their own buckets")}</span>
            </label>
            <label class="form-control">
              <span class="label-text text-sm">{gettext("Libraries per user")}</span>
              <input
                type="number"
                name="user_libraries[limit]"
                min="0"
                max="1000"
                value={@user_library_limit}
                class="input input-sm input-bordered w-28"
              />
            </label>
            <label
              class="form-control"
              title={
                gettext(
                  "How much of the site's storage each person's libraries may use: originals and the sizes made from them. Blank for no limit. Libraries on their own bucket do not count."
                )
              }
            >
              <span class="label-text text-sm">{gettext("Storage per user (MB)")}</span>
              <input
                type="number"
                name="user_libraries[quota_mb]"
                min="0"
                value={@quota_mb}
                placeholder={gettext("No limit")}
                class="input input-sm input-bordered w-32"
              />
            </label>
            <label class="form-control">
              <span class="label-text text-sm">{gettext("Private links last (hours)")}</span>
              <input
                type="number"
                name="user_libraries[window_hours]"
                min="1"
                max="720"
                value={@window_hours}
                class="input input-sm input-bordered w-28"
              />
            </label>
            <button type="submit" class="btn btn-sm btn-primary">{gettext("Save")}</button>
          </form>

          <div :if={@user_rows == []} class="text-sm text-base-content/60">
            {gettext("No user libraries yet.")}
          </div>

          <div :if={@user_rows != []} class="overflow-x-auto">
            <table class="table table-zebra">
              <thead>
                <tr>
                  <th>{gettext("Name")}</th>
                  <th>{gettext("Owner")}</th>
                  <th>{gettext("Visibility")}</th>
                  <th>{gettext("Storage")}</th>
                  <th class="text-right">{gettext("Members")}</th>
                  <th class="text-right">{gettext("Files")}</th>
                  <th class="text-right">{gettext("Size")}</th>
                  <th></th>
                </tr>
              </thead>
              <tbody>
                <tr :for={%{library: library} = row <- @user_rows} id={"#{@id}-user-#{library.uuid}"}>
                  <td>
                    <span class="font-medium">{library.name}</span>
                    <.link
                      href={LibraryPreferences.library_url(library, @scope)}
                      class="block max-w-sm break-all text-xs text-base-content/60 hover:underline"
                    >{LibraryPreferences.library_url(library, @scope)}</.link>
                    <span :if={library.trashed_at} class="badge badge-sm badge-warning ml-2">
                      {gettext("Trashed")}
                    </span>
                  </td>
                  <td class="text-sm">
                    {(library.owner &&
                        (User.delivery_email(library.owner) || User.display_name(library.owner))) ||
                      "—"}
                  </td>
                  <td class="text-sm">
                    <span :if={Libraries.suspended?(library)} class="badge badge-warning badge-sm">
                      {gettext("Suspended")}
                    </span>
                    <span
                      :if={!Libraries.suspended?(library) and library.visibility == "site"}
                      class="badge badge-info badge-soft badge-sm"
                    >
                      {if library.settings["public_audience"] == "authenticated",
                        do: gettext("Signed-in users"),
                        else: gettext("Public")}
                    </span>
                    <span
                      :if={!Libraries.suspended?(library) and library.visibility == "private"}
                      class="badge badge-ghost badge-sm"
                    >
                      {gettext("Private")}
                    </span>
                  </td>
                  <td class="text-sm">{storage_label(row.own_storage)}</td>
                  <td class="text-right">{row.members}</td>
                  <td class="text-right">{row.files}</td>
                  <td class="text-right">{Format.bytes(row.bytes)}</td>
                  <td class="text-right">
                    <button
                      :if={library.visibility == "site" and is_nil(library.trashed_at)}
                      type="button"
                      phx-click="suspend"
                      phx-target={@myself}
                      phx-value-uuid={library.uuid}
                      phx-value-action={
                        if Libraries.suspended?(library), do: "unsuspend", else: "suspend"
                      }
                      data-confirm={
                        if Libraries.suspended?(library),
                          do: gettext("Bring “%{name}” back online?", name: library.name),
                          else:
                            gettext(
                              "Take the public library “%{name}” offline? It answers as private until you bring it back; nothing is deleted.",
                              name: library.name
                            )
                      }
                      class="btn btn-xs btn-ghost"
                    >
                      <.icon name="hero-no-symbol" class="w-4 h-4" />
                      {if Libraries.suspended?(library),
                        do: gettext("Restore"),
                        else: gettext("Suspend")}
                    </button>
                    <button
                      :if={is_nil(library.trashed_at)}
                      type="button"
                      class="btn btn-xs btn-outline"
                      phx-click="preferences"
                      phx-target={@myself}
                      phx-value-uuid={library.uuid}
                    >
                      {gettext("Settings")}
                    </button>
                    <.link
                      :if={is_nil(library.trashed_at)}
                      navigate={Routes.path("/admin/libraries/#{library.uuid}")}
                      class="btn btn-xs btn-ghost"
                      title={gettext("Opening a user's library is recorded in the audit log.")}
                    >
                      <.icon name="hero-eye" class="w-4 h-4" /> {gettext("Open")}
                    </.link>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
