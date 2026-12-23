defmodule PhoenixKitWeb.Live.Modules.Storage.ProfilesComponent do
  @moduledoc """
  The Storage profiles tab of Settings → Media (V205): where each library's
  bytes live.

  A profile lists buckets and says, for each, its role (`primary` is
  written and served, `replica` is served when no primary has the copy,
  `backup` is written but never served), an upload order (a fixed write
  priority, shown only where the profile has more buckets than copies; empty
  is the shuffled pool), a serve order and a status (`read_only` keeps
  serving and gets no new files, `draining` has its files moved to the
  profile's other buckets). The profile also says how many copies every
  file gets on local buckets and on cloud ones (the cloud count can be set only
  where the profile has a cloud bucket), and how many copies an upload needs to
  succeed. A bucket holds everything the profile sends it, an original and what
  is made from it, except a backup marked "Originals only", which keeps the
  originals and none of the sizes and tiles made from them.

  Every library without its own profile uses the Default, which every
  bucket joins when it is created. Any change bumps the profile's revision,
  and the reconciler moves its files by itself (the Health page shows what
  is left). A library names its profile when it is created (Libraries tab → New
  library) and keeps it; to move where its files live, change the profile's
  buckets here.
  """
  use PhoenixKitWeb, :live_component

  alias Phoenix.LiveView.JS
  alias PhoenixKit.Modules.Storage

  alias PhoenixKit.Modules.Storage.{
    Bucket,
    CDNSource,
    KeyLayout,
    ProfileBucket,
    Profiles,
    StorageProfile
  }

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Modules.Storage.{BucketInfo, BucketUsage}

  import PhoenixKitWeb.Components.Core.Input, only: [translate_error: 1]
  import PhoenixKitWeb.Components.Core.SaveButton, only: [save_button: 1]

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       profiles: nil,
       profile_uuid: nil,
       scope: nil
     )}
  end

  @impl true
  def update(assigns, socket) do
    changed_profile? = socket.assigns.profile_uuid != assigns.profile_uuid
    socket = assign(socket, assigns)

    if changed_profile? or is_nil(socket.assigns.profiles) do
      {:ok,
       socket
       |> assign(creating: false, dirty: MapSet.new(), saved: MapSet.new(), layout: nil)
       |> load()}
    else
      {:ok, socket}
    end
  end

  defp list_path, do: Routes.path("/admin/settings/media?tab=profiles")

  defp edit_path(profile),
    do: Routes.path("/admin/settings/media?tab=profiles&profile=#{profile.uuid}")

  defp load(socket) do
    profiles = Profiles.list_profiles()
    profile = Enum.find(profiles, &(&1.uuid == socket.assigns.profile_uuid))

    socket =
      assign(socket,
        profiles: profiles,
        profile: profile,
        in_use: Map.new(profiles, &{&1.uuid, Profiles.libraries_using(&1.uuid)})
      )

    if profile do
      buckets = Storage.list_buckets()
      uuids = Enum.map(buckets, & &1.uuid)

      assign(socket,
        buckets: buckets,
        cdn_sources: CDNSource.mappings(uuids),
        bucket_usage: Profiles.bucket_usage(uuids)
      )
    else
      socket
    end
  end

  # A form changed (`phx-change`): its Save button comes alive and says so. The
  # key names the form — `profile_key/1`, `row_key/2` — and arrives from the
  # client, so it is only ever a member of a set.
  @impl true
  def handle_event("dirty", %{"key" => key} = params, socket) when is_binary(key) do
    {:noreply,
     socket
     |> remember_layout(params)
     |> assign(
       dirty: MapSet.put(socket.assigns.dirty, key),
       saved: MapSet.delete(socket.assigns.saved, key)
     )}
  end

  # After a reconnect LiveView replays every form's values as a change, which is
  # not an edit: the forms come back as stored and nothing is unsaved. A
  # recovered form goes to this event, not to "dirty" (`phx-auto-recover`).
  def handle_event("recover", _params, socket), do: {:noreply, socket}

  def handle_event("new", _params, socket), do: {:noreply, assign(socket, :creating, true)}
  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :creating, false)}

  def handle_event("create", %{"profile" => params}, socket) do
    case Profiles.create_profile(params, actor(socket)) do
      {:ok, profile} ->
        {:noreply,
         socket
         |> push_patch(to: edit_path(profile))
         |> flash(:info, gettext("Storage profile \"%{name}\" created", name: profile.name))}

      {:error, changeset} ->
        {:noreply, flash(socket, :error, error_message(changeset))}
    end
  end

  def handle_event("save_profile", %{"uuid" => uuid, "profile" => params}, socket) do
    with %StorageProfile{} = profile <- find(socket, uuid),
         {:ok, _} <- Profiles.update_profile(profile, params, actor(socket)) do
      {:noreply,
       socket
       |> assign(:layout, nil)
       |> load()
       |> mark_saved(profile_key(uuid))
       |> flash(:info, gettext("Storage profile saved"))}
    else
      nil -> {:noreply, socket}
      {:error, changeset} -> {:noreply, flash(socket, :error, error_message(changeset))}
    end
  end

  def handle_event("delete_profile", %{"uuid" => uuid}, socket) do
    with %StorageProfile{} = profile <- find(socket, uuid),
         {:ok, _} <- Profiles.delete_profile(profile, actor(socket)) do
      {:noreply,
       socket |> push_patch(to: list_path()) |> flash(:info, gettext("Storage profile deleted"))}
    else
      nil ->
        {:noreply, socket}

      {:error, :default} ->
        {:noreply, flash(socket, :error, gettext("The Default profile cannot be deleted."))}

      {:error, :in_use} ->
        {:noreply, flash(socket, :error, in_use_message(find(socket, uuid)))}

      {:error, _changeset} ->
        {:noreply, flash(socket, :error, gettext("The storage profile could not be deleted."))}
    end
  end

  def handle_event("add_bucket", %{"uuid" => uuid, "bucket_uuid" => bucket_uuid}, socket) do
    with %StorageProfile{} = profile <- find(socket, uuid),
         true <- Enum.any?(socket.assigns.buckets, &(to_string(&1.uuid) == bucket_uuid)),
         {:ok, _} <-
           Profiles.put_bucket(
             profile,
             bucket_uuid,
             %{serve_order: next_serve_order(profile)},
             actor(socket)
           ) do
      {:noreply, socket |> load() |> flash(:info, added_message(socket, profile, bucket_uuid))}
    else
      {:error, changeset} -> {:noreply, flash(socket, :error, error_message(changeset))}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save_row", %{"uuid" => uuid, "bucket_uuid" => bucket_uuid} = params, socket) do
    attrs = Map.get(params, "row", %{})

    with %StorageProfile{} = profile <- find(socket, uuid),
         true <- Enum.any?(profile.buckets, &(to_string(&1.bucket_uuid) == bucket_uuid)),
         {:ok, _} <- Profiles.put_bucket(profile, bucket_uuid, attrs, actor(socket)) do
      {:noreply,
       socket
       |> load()
       |> mark_saved(row_key(uuid, bucket_uuid))
       |> flash(:info, gettext("Bucket settings saved"))}
    else
      {:error, changeset} ->
        {:noreply, socket |> load() |> flash(:error, error_message(changeset))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("remove_bucket", %{"uuid" => uuid, "bucket_uuid" => bucket_uuid}, socket) do
    case find(socket, uuid) do
      %StorageProfile{} = profile ->
        case Profiles.remove_bucket(profile, bucket_uuid, actor(socket)) do
          :ok ->
            {:noreply,
             socket
             |> load()
             |> assign(:dirty, MapSet.delete(socket.assigns.dirty, row_key(uuid, bucket_uuid)))
             |> flash(
               :info,
               gettext(
                 "Bucket taken out of the profile. Its files are copied to the profile's other buckets, then removed from it."
               )
             )}

          {:error, reason} ->
            {:noreply, flash(socket, :error, error_message(reason))}
        end

      nil ->
        {:noreply, socket}
    end
  end

  defp profile_key(profile_uuid), do: "profile:#{profile_uuid}"

  # The layout being chosen in a profile's form, before it is saved: the table
  # beside the select follows the select, not the stored value. The form says
  # which profile it is (`uuid`) and the value arrives from the client, so it is
  # only ever one of the layouts.
  defp remember_layout(socket, %{"uuid" => uuid, "profile" => %{"key_levels" => levels}})
       when is_binary(uuid) and is_binary(levels) do
    case Integer.parse(levels) do
      {n, ""} -> if KeyLayout.valid?(n), do: assign(socket, :layout, n), else: socket
      _ -> socket
    end
  end

  defp remember_layout(socket, _params), do: socket

  defp levels_label(0), do: gettext("Flat")
  defp levels_label(n), do: ngettext("%{count} level", "%{count} levels", n)

  # 1000000 -> "1,000,000"
  defp count_label(n) do
    n |> Integer.to_string() |> String.replace(~r/(\d)(?=(\d{3})+$)/, "\\1,")
  end

  defp rating_badge(:comfortable), do: {"badge-success", gettext("Comfortable")}
  defp rating_badge(:slow), do: {"badge-warning", gettext("Slow to list and back up")}
  defp rating_badge(:too_many), do: {"badge-error", gettext("Too many")}
  defp row_key(profile_uuid, bucket_uuid), do: "row:#{profile_uuid}:#{bucket_uuid}"

  defp mark_saved(socket, key) do
    assign(socket,
      dirty: MapSet.delete(socket.assigns.dirty, key),
      saved: MapSet.put(socket.assigns.saved, key)
    )
  end

  # Who is acting, for the history (`Storage.Audit`).
  defp actor(socket), do: PhoenixKitWeb.Actor.opts(socket.assigns.scope)

  # Names the site libraries that stand in the way; a user's library is private
  # to its owner, so those are only counted.
  defp in_use_message(%StorageProfile{} = profile) do
    %{names: names, user_libraries: users} = Profiles.library_names_using(profile.uuid)

    libraries =
      names ++
        if users > 0,
          do: [ngettext("%{count} personal library", "%{count} personal libraries", users)],
          else: []

    gettext(
      "\"%{profile}\" cannot be deleted: it is used by %{libraries}. A library keeps the profile it was created on, so the profile stays while any library is on it.",
      profile: profile.name,
      libraries: Enum.join(libraries, ", ")
    )
  end

  defp find(%{assigns: %{profile: %StorageProfile{uuid: uuid} = profile}}, uuid), do: profile
  defp find(_socket, _uuid), do: nil

  defp next_serve_order(profile),
    do: (profile.buckets |> Enum.map(& &1.serve_order) |> Enum.max(fn -> 0 end)) + 1

  defp flash(socket, kind, message) do
    send(self(), {__MODULE__, {:flash, kind, message}})
    socket
  end

  defp error_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(&translate_error/1)
    |> Enum.map_join("; ", fn {field, messages} ->
      "#{Phoenix.Naming.humanize(field)}: #{Enum.join(messages, ", ")}"
    end)
  end

  defp role_label("primary"), do: gettext("Primary")
  defp role_label("replica"), do: gettext("Replica")
  defp role_label("backup"), do: gettext("Backup")

  defp status_label("active"), do: gettext("Active")
  defp status_label("read_only"), do: gettext("Read-only (no new files)")
  defp status_label("draining"), do: gettext("Draining (moving files out)")

  # The columns of the bucket rows. The header and every row share it, so each
  # control sits under its own heading. Every row is a grid of its own, so the
  # widths are fixed, not `auto`: the last column (Save and remove) is as wide as
  # its two controls need, and its note wraps under the button instead of
  # widening it.
  defp columns,
    do: "grid grid-cols-[minmax(9rem,2fr)_6.5rem_5.5rem_5rem_12rem_9.5rem] gap-2"

  # Save and remove stay in view when the table is wider than the page: the
  # scrolling part is the settings, not the way to act on them.
  defp actions_cell, do: "sticky right-0 flex items-center justify-end gap-1 bg-base-100"

  # What the copy counts mean with the buckets the profile has now: the numbers
  # alone read the same with one bucket and with five. The arithmetic is
  # `Profiles.copies_advice/1`'s, which the bucket form shares. A list of
  # `{severity, text}`, the worst first.
  defp copies_hints(profile) do
    %{writable: writable, local: local, cloud: cloud} = Profiles.copies_advice(profile)

    if writable == 0 do
      [{:error, gettext("No bucket can take new files now, so uploads fail.")}]
    else
      Enum.reject(
        [
          shortfall(:local, local),
          shortfall(:cloud, cloud),
          cloud_unused(cloud),
          spread(:local, local),
          spread(:cloud, cloud)
        ],
        &is_nil/1
      )
    end
  end

  # More copies wanted of a kind than there are buckets of it to hold them.
  defp shortfall(:local, %{copies: copies, buckets: buckets}) when copies > buckets do
    {:warning,
     ngettext(
       "%{copies} local copies are wanted, but only %{count} local bucket takes new files, so each file gets %{count}.",
       "%{copies} local copies are wanted, but only %{count} local buckets take new files, so each file gets %{count}.",
       buckets,
       copies: copies
     )}
  end

  defp shortfall(:cloud, %{copies: copies, buckets: buckets}) when copies > buckets do
    {:warning,
     ngettext(
       "%{copies} cloud copies are wanted, but only %{count} cloud bucket takes new files, so each file gets %{count}.",
       "%{copies} cloud copies are wanted, but only %{count} cloud buckets take new files, so each file gets %{count}.",
       buckets,
       copies: copies
     )}
  end

  defp shortfall(_kind, _advice), do: nil

  # A cloud bucket that nothing is sent to: the usual reason is a count never set.
  defp cloud_unused(%{buckets: buckets, copies: 0}) when buckets > 0 do
    {:info,
     gettext(
       "The cloud buckets hold nothing at 0 cloud copies. Set Cloud copies to keep a copy off this server."
     )}
  end

  defp cloud_unused(_advice), do: nil

  # Fewer copies than primaries: each file goes to some of them, picked by
  # upload order, otherwise at random: spread, not mirrored. Replicas and
  # backups take part only when the count passes the primaries.
  defp spread(:local, %{copies: copies, primaries: primaries})
       when copies > 0 and primaries > copies do
    {:info,
     gettext(
       "%{count} local buckets take new files and each file is stored on %{copies} of them, picked by upload order, otherwise at random: files are spread across them, not mirrored.",
       count: primaries,
       copies: copies
     )}
  end

  defp spread(:cloud, %{copies: copies, primaries: primaries})
       when copies > 0 and primaries > copies do
    {:info,
     gettext(
       "%{count} cloud buckets take new files and each file is stored on %{copies} of them, picked by upload order, otherwise at random: files are spread across them, not mirrored.",
       count: primaries,
       copies: copies
     )}
  end

  defp spread(_kind, _advice), do: nil

  # Whether the upload order can change anything for `row`: only a bucket that
  # is written at all, of a kind with more writable buckets than copies.
  defp upload_order_matters?(advice, row) do
    row.status == "active" and row.bucket.enabled and
      Map.fetch!(advice, Bucket.group(row.bucket)).order_matters
  end

  # The replicas and backups no count reaches, of either kind.
  defp idle_buckets(profile) do
    %{local: local, cloud: cloud} = Profiles.copies_advice(profile)
    local.idle ++ cloud.idle
  end

  # The cloud count can be set only where there is a cloud bucket to hold it.
  defp cloud_available?(profile) do
    Enum.any?(profile.buckets, fn row ->
      row.status == "active" and row.bucket.enabled and Bucket.group(row.bucket) == :cloud
    end)
  end

  defp hint_class(:error), do: "text-error"
  defp hint_class(:warning), do: "text-warning"
  defp hint_class(:info), do: "text-base-content/60"

  # The other profiles that list a bucket: what sharing it means. A bucket is
  # one physical place with one on/off switch, size limit and set of keys, so
  # a profile that lists it is tied to every other one that does.
  defp used_elsewhere(usage, bucket_uuid, profile_uuid) do
    usage
    |> Map.get(to_string(bucket_uuid), [])
    |> Enum.reject(&(&1.profile_uuid == to_string(profile_uuid)))
  end

  # "Default, Archive, 2 personal storage profiles": a user's own profile is
  # counted, never named.
  defp profile_names(others) do
    {personal, site} = Enum.split_with(others, &is_binary(&1.owner_uuid))

    personal_text =
      case length(personal) do
        0 ->
          []

        count ->
          [
            ngettext(
              "%{count} personal storage profile",
              "%{count} personal storage profiles",
              count
            )
          ]
      end

    Enum.join(Enum.map(site, & &1.name) ++ personal_text, ", ")
  end

  defp shared_note(others) do
    gettext(
      "Also used by %{used_by}. A bucket's on/off switch, size limit and keys belong to the bucket, so they apply to every profile that lists it.",
      used_by: BucketUsage.used_by_text(others)
    )
  end

  defp added_message(socket, profile, bucket_uuid) do
    case used_elsewhere(socket.assigns.bucket_usage, bucket_uuid, profile.uuid) do
      [] ->
        gettext("Bucket added to the profile")

      others ->
        gettext(
          "Bucket added to the profile. It is shared with %{profiles}: its on/off switch, size limit and keys apply to all of them.",
          profiles: profile_names(others)
        )
    end
  end

  # The buckets a profile can still take, those no other profile uses first,
  # each one that is used elsewhere saying where.
  defp add_options(profile, buckets, usage) do
    profile
    |> not_in(buckets)
    |> Enum.map(fn bucket ->
      case used_elsewhere(usage, bucket.uuid, profile.uuid) do
        [] ->
          {0, bucket.name, bucket.uuid, bucket.name}

        others ->
          label =
            gettext("%{bucket} (also in %{profiles})",
              bucket: bucket.name,
              profiles: profile_names(others)
            )

          {1, bucket.name, bucket.uuid, label}
      end
    end)
    |> Enum.sort()
    |> Enum.map(fn {_shared, _name, uuid, label} -> {uuid, label} end)
  end

  defp not_in(profile, buckets) do
    used = MapSet.new(profile.buckets, &to_string(&1.bucket_uuid))
    Enum.reject(buckets, &MapSet.member?(used, to_string(&1.uuid)))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="my-6">
      <div :if={is_nil(@profile)} class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <div class="flex flex-wrap justify-between items-center gap-2 mb-2">
            <h2 class="card-title text-lg">
              <.icon name="hero-server-stack" class="w-6 h-6 mr-2" /> {gettext("Storage profiles")}
            </h2>
            <button
              :if={not @creating}
              type="button"
              class="btn btn-primary"
              phx-click="new"
              phx-target={@myself}
            >
              <.icon name="hero-plus" class="w-4 h-4 mr-1" /> {gettext("New profile")}
            </button>
          </div>
          <p class="text-sm text-base-content/70">
            {gettext("Profiles set where libraries keep their files and how many copies they store.")}
          </p>

          <form
            :if={@creating}
            id={"#{@id}-new"}
            phx-submit="create"
            phx-target={@myself}
            class="flex flex-wrap items-center gap-2 mt-4"
          >
            <input
              type="text"
              name="profile[name]"
              id={"#{@id}-new-name"}
              class="input input-sm w-64"
              placeholder={gettext("Profile name")}
              aria-label={gettext("Profile name")}
              maxlength="255"
              required
              autofocus
            />
            <button type="button" class="btn btn-sm btn-ghost" phx-click="cancel" phx-target={@myself}>
              {gettext("Cancel")}
            </button>
            <button type="submit" class="btn btn-sm btn-primary">{gettext("Create")}</button>
          </form>
          <div class="mt-3">
            <div
              class="hidden sm:grid sm:grid-cols-[minmax(0,1.4fr)_minmax(0,2.6fr)_repeat(3,minmax(0,0.8fr))_4rem] gap-3 border-b border-base-300 px-2 py-2 text-xs font-semibold text-base-content/70"
              aria-hidden="true"
            >
              <span>{gettext("Profile")}</span>
              <span>{gettext("Buckets")}</span>
              <span>{gettext("Libraries")}</span>
              <span>{gettext("Local copies")}</span>
              <span>{gettext("Cloud copies")}</span>
            </div>
            <ul class="divide-y divide-base-200">
              <li
                :for={profile <- @profiles}
                id={"#{@id}-summary-#{profile.uuid}"}
                class="grid grid-cols-2 sm:grid-cols-[minmax(0,1.4fr)_minmax(0,2.6fr)_repeat(3,minmax(0,0.8fr))_4rem] items-center gap-x-3 gap-y-1 px-2 py-3"
              >
                <div class="flex flex-wrap items-center gap-2 min-w-0">
                  <span class="font-semibold break-all">{profile.name}</span>
                  <span :if={profile.is_default} class="badge badge-sm badge-ghost">{gettext(
                    "Default"
                  )}</span>
                </div>
                <div class="col-span-2 min-w-0 sm:col-span-1">
                  <div class="flex items-baseline gap-2">
                    <span class="shrink-0 text-sm tabular-nums text-base-content/70">
                      <span class="sm:sr-only">{gettext("Buckets")}</span>
                      {length(profile.buckets)}
                    </span>
                    <ul :if={profile.buckets != []} class="min-w-0 space-y-1.5 text-sm">
                      <li :for={row <- profile.buckets} class="leading-snug">
                        <.pk_link
                          navigate={"/admin/settings/media/buckets/#{row.bucket_uuid}"}
                          class="link link-hover font-medium wrap-anywhere"
                        >{row.bucket.name}</.pk_link>
                        <div class="text-xs text-base-content/70">
                          {BucketInfo.service(row.bucket, @bucket_connections) ||
                            BucketInfo.type(row.bucket)} · {role_label(row.role)}
                          <span :if={row.role == "backup" && row.stores == "originals"}>
                            · {gettext("Originals only")}
                          </span>
                          <span :if={not row.bucket.enabled} class="text-error">
                            · {gettext("Disabled")}
                          </span>
                          <span :if={row.status != "active"} class="text-warning">
                            · {status_label(row.status)}
                          </span>
                        </div>
                      </li>
                    </ul>
                  </div>
                </div>
                <span
                  :for={
                    {label, value} <- [
                      {gettext("Libraries"), @in_use[profile.uuid]},
                      {gettext("Local copies"), profile.copies_local},
                      {gettext("Cloud copies"), profile.copies_cloud}
                    ]
                  }
                  class="text-sm tabular-nums"
                >
                  <span class="text-base-content/70 sm:sr-only">{label}</span>
                  {value}
                </span>
                <.link
                  patch={edit_path(profile)}
                  class="btn btn-sm btn-outline col-start-2 row-start-1 justify-self-end sm:col-start-6"
                >
                  {gettext("Edit")} <span class="sr-only">{profile.name}</span>
                </.link>
              </li>
            </ul>
          </div>
        </div>
      </div>

      <div :if={@profile} id={"#{@id}-#{@profile.uuid}"} class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <.link
            patch={list_path()}
            class="link link-hover inline-flex items-center gap-1 text-sm w-fit"
            data-confirm={MapSet.size(@dirty) > 0 && gettext("Discard unsaved changes?")}
          >
            <.icon name="hero-arrow-left" class="size-4" /> {gettext("Storage profiles")}
          </.link>
          <div class="flex flex-wrap items-center gap-2 my-2">
            <h2 class="card-title break-all">{@profile.name}</h2>
            <span :if={@profile.is_default} class="badge badge-ghost">{gettext("Default")}</span>
            <span class="text-sm text-base-content/60">
              {ngettext(
                "Used by %{count} library.",
                "Used by %{count} libraries.",
                Map.get(@in_use, @profile.uuid, 0)
              )}
            </span>
            <button
              :if={not @profile.is_default}
              type="button"
              class="btn btn-sm btn-ghost text-error ml-auto"
              disabled={Map.get(@in_use, @profile.uuid, 0) > 0}
              phx-click="delete_profile"
              phx-value-uuid={@profile.uuid}
              phx-target={@myself}
              data-confirm={gettext("Delete this storage profile?")}
            >
              <.icon name="hero-trash" class="w-4 h-4" /> {gettext("Delete")}
            </button>
          </div>
          <form
            id={"#{@id}-form-#{@profile.uuid}"}
            phx-change="dirty"
            phx-auto-recover="recover"
            phx-submit="save_profile"
            phx-target={@myself}
            class="flex flex-wrap items-end gap-4"
          >
            <input type="hidden" name="uuid" value={@profile.uuid} />
            <input type="hidden" name="key" value={profile_key(@profile.uuid)} />
            <label class="flex flex-col gap-1">
              <span class="label-text text-sm">{gettext("Name")}</span>
              <input
                type="text"
                name="profile[name]"
                value={@profile.name}
                maxlength="255"
                required
                class="input input-sm input-bordered w-56"
              />
            </label>
            <label class="flex flex-col gap-1">
              <span class="label-text text-sm">{gettext("Local copies")}</span>
              <input
                type="number"
                name="profile[copies_local]"
                min="0"
                max="5"
                value={@profile.copies_local}
                title={gettext("How many copies of each file are kept on this server's own disks.")}
                class="input input-sm input-bordered w-24"
              />
            </label>
            <label class="flex flex-col gap-1">
              <span class="label-text text-sm">{gettext("Cloud copies")}</span>
              <input
                type="number"
                name="profile[copies_cloud]"
                min="0"
                max="5"
                value={@profile.copies_cloud}
                disabled={@profile.copies_cloud == 0 and not cloud_available?(@profile)}
                title={
                  if cloud_available?(@profile),
                    do:
                      gettext(
                        "How many copies of each file are kept in the cloud, so a file survives the server."
                      ),
                    else: gettext("Add a cloud bucket to this profile to keep copies in the cloud.")
                }
                class="input input-sm input-bordered w-24"
              />
            </label>
            <label class="flex flex-col gap-1">
              <span class="label-text text-sm">{gettext("Copies needed to accept an upload")}</span>
              <input
                type="number"
                name="profile[min_copies_on_write]"
                min="1"
                max="5"
                value={@profile.min_copies_on_write}
                class="input input-sm input-bordered w-24"
              />
            </label>

            <% levels = @layout || @profile.key_levels %>
            <details
              id={"#{@id}-layout-#{@profile.uuid}"}
              class="basis-full rounded-box bg-base-200 px-3 py-2 text-sm space-y-2"
              phx-mounted={JS.ignore_attributes(["open"])}
            >
              <summary class="cursor-pointer font-medium">
                {gettext("Folder layout for new files")}
              </summary>
              <label class="flex flex-col gap-1">
                <span class="label-text text-sm">{gettext("Folder levels")}</span>
                <select
                  name="profile[key_levels]"
                  class="select select-sm select-bordered w-36"
                  title={gettext("How many hash folders new files are spread over on a local disk.")}
                >
                  <option
                    :for={n <- KeyLayout.levels()}
                    value={n}
                    selected={n == levels}
                  >
                    {levels_label(n)}
                  </option>
                </select>
              </label>
              <p class="text-xs text-base-content/70">
                {gettext(
                  "On a local disk a file lives in a folder named after its content, inside hash folders. Spread over more levels, no folder gets crowded in a large library. Files already stored stay where they are; a cloud bucket has no folders and does not care."
                )}
              </p>
              <code class="text-xs break-all">
                {KeyLayout.path("lib-1a2b3c", "22e8b907…", levels)}/…
              </code>
              <table class="table table-xs w-auto">
                <thead>
                  <tr>
                    <th>{gettext("Files in a library")}</th>
                    <th>{gettext("Folders in the busiest folder")}</th>
                    <th></th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={{files, per, rating} <- KeyLayout.table(levels)}>
                    <td>{count_label(files)}</td>
                    <td>{count_label(per)}</td>
                    <td>
                      <% {tone, label} = rating_badge(rating) %>
                      <span class={["badge badge-sm", tone]}>{label}</span>
                    </td>
                  </tr>
                </tbody>
              </table>
              <p class="text-xs text-base-content/60">
                {gettext("Comfortable up to about %{files} files in a library.",
                  files: count_label(KeyLayout.comfortable_up_to(levels))
                )}
              </p>
            </details>
            <.save_button
              dirty={MapSet.member?(@dirty, profile_key(@profile.uuid))}
              saved={MapSet.member?(@saved, profile_key(@profile.uuid))}
            />
          </form>

          <h3 class="mt-5 text-base font-semibold">{gettext("Buckets")}</h3>
          <p class="text-sm text-base-content/70">
            {gettext(
              "When buckets or copy counts change, files are copied or moved in the background. Follow progress on the Health tab."
            )}
          </p>
          <p
            :for={{severity, text} <- copies_hints(@profile)}
            :if={@profile.buckets != []}
            class={["text-sm mt-3", hint_class(severity)]}
          >
            {text}
          </p>

          <% advice = Profiles.copies_advice(@profile) %>
          <% idle = idle_buckets(@profile) %>
          <div
            :if={idle != []}
            id={"#{@id}-advice-#{@profile.uuid}"}
            class="mt-2 rounded-box bg-base-200 px-3 py-2 text-sm"
          >
            {gettext("Not used at this copy count: %{names}.", names: Enum.join(idle, ", "))}
          </div>

          <p :if={@profile.buckets == []} class="rounded-box bg-base-200 px-3 py-2 text-sm">
            {gettext("No buckets yet: uploads to a library on this profile fail.")}
          </p>
          <div :if={@profile.buckets != []} class="overflow-x-auto mt-4">
            <div class="min-w-[52rem]">
              <div class={[
                columns(),
                "items-end px-2 pb-2 text-xs font-semibold text-base-content/60"
              ]}>
                <span>{gettext("Bucket")}</span>
                <span
                  class="tooltip tooltip-bottom text-left"
                  data-tip={
                    gettext(
                      "Primary: written and served. Replica: written when more copies are wanted than there are primaries; served only if no primary has the file. Backup: written, never served."
                    )
                  }
                >
                  {gettext("Role")}
                </span>
                <span
                  class="tooltip tooltip-bottom text-left"
                  data-tip={
                    gettext(
                      "Used when the profile has more buckets than copies: lower numbers get new files first, and buckets with no number take turns at random. Shown only where it can matter."
                    )
                  }
                >
                  {gettext("Upload order")}
                </span>
                <span
                  class="tooltip tooltip-bottom text-left"
                  data-tip={
                    gettext(
                      "When a file is on several buckets, the one with the lowest number serves it."
                    )
                  }
                >
                  {gettext("Serve order")}
                </span>
                <span>{gettext("Status")}</span>
                <span></span>
              </div>

              <form
                :for={row <- @profile.buckets}
                id={"#{@id}-row-#{@profile.uuid}-#{row.bucket_uuid}"}
                phx-change="dirty"
                phx-auto-recover="recover"
                phx-submit="save_row"
                phx-target={@myself}
                class={[columns(), "items-center border-t border-base-200 px-2 py-2"]}
              >
                <input type="hidden" name="uuid" value={@profile.uuid} />
                <input type="hidden" name="bucket_uuid" value={row.bucket_uuid} />
                <input type="hidden" name="key" value={row_key(@profile.uuid, row.bucket_uuid)} />

                <div id={"#{@id}-#{@profile.uuid}-#{row.bucket_uuid}"} class="min-w-0">
                  <span class="font-medium break-words">{row.bucket.name}</span>
                  <span class="badge badge-ghost badge-sm ml-1">{row.bucket.provider}</span>
                  <span :if={not row.bucket.enabled} class="badge badge-error badge-sm ml-1">
                    {gettext("Disabled")}
                  </span>
                  <.link
                    :if={
                      row.role != "backup" && row.bucket.enabled &&
                        Scope.has_module_access?(@scope, "integrations_system")
                    }
                    navigate={
                      PhoenixKit.Utils.Routes.path(
                        CDNSource.setup_path(
                          row.bucket_uuid,
                          @cdn_sources[row.bucket_uuid]
                        )
                      )
                    }
                    class="link text-xs"
                  >{if @cdn_sources[row.bucket_uuid],
                    do: @cdn_sources[row.bucket_uuid].name,
                    else: gettext("Configure CDN")}</.link>
                  <% others = used_elsewhere(@bucket_usage, row.bucket_uuid, @profile.uuid) %>
                  <div :if={others != []} class="mt-1">
                    <span
                      id={"#{@id}-shared-#{@profile.uuid}-#{row.bucket_uuid}"}
                      class="badge badge-warning badge-sm h-auto gap-1 whitespace-normal text-left"
                      title={shared_note(others)}
                    >
                      <.icon name="hero-link" class="w-3 h-3 shrink-0" />
                      {gettext("Also in %{profiles}", profiles: profile_names(others))}
                    </span>
                  </div>
                </div>

                <div class="space-y-1">
                  <select name="row[role]" class="select select-sm select-bordered w-full">
                    <option
                      :for={role <- ProfileBucket.roles()}
                      value={role}
                      selected={row.role == role}
                    >
                      {role_label(role)}
                    </option>
                  </select>
                  <label
                    :if={row.role == "backup"}
                    id={"#{@id}-stores-#{@profile.uuid}-#{row.bucket_uuid}"}
                    class="flex cursor-pointer items-center gap-2 text-xs"
                    title={
                      gettext(
                        "Keep only the originals on this backup, not the sizes and tiles, which can be made again from them."
                      )
                    }
                  >
                    <input type="hidden" name="row[stores]" value="all" />
                    <input
                      type="checkbox"
                      name="row[stores]"
                      value="originals"
                      checked={row.stores == "originals"}
                      class="checkbox checkbox-xs"
                    />
                    <span>{gettext("Originals only")}</span>
                  </label>
                </div>
                <input
                  :if={upload_order_matters?(advice, row)}
                  type="number"
                  name="row[write_priority]"
                  min="1"
                  value={row.write_priority}
                  placeholder={gettext("Random")}
                  class="input input-sm input-bordered w-full"
                />
                <span
                  :if={not upload_order_matters?(advice, row)}
                  id={"#{@id}-order-na-#{@profile.uuid}-#{row.bucket_uuid}"}
                  class="tooltip tooltip-bottom text-center text-base-content/40"
                  data-tip={
                    gettext("Every writable bucket gets a copy, so the order does not matter.")
                  }
                >
                  —
                </span>
                <input
                  type="number"
                  name="row[serve_order]"
                  min="0"
                  value={row.serve_order}
                  class="input input-sm input-bordered w-full"
                />
                <select name="row[status]" class="select select-sm select-bordered w-full">
                  <option
                    :for={status <- ProfileBucket.statuses()}
                    value={status}
                    selected={row.status == status}
                  >
                    {status_label(status)}
                  </option>
                </select>
                <div class={actions_cell()}>
                  <.save_button
                    dirty={MapSet.member?(@dirty, row_key(@profile.uuid, row.bucket_uuid))}
                    saved={MapSet.member?(@saved, row_key(@profile.uuid, row.bucket_uuid))}
                  />
                  <button
                    type="button"
                    class="btn btn-xs btn-ghost text-error"
                    title={gettext("Remove from profile")}
                    aria-label={gettext("Remove from profile")}
                    phx-click="remove_bucket"
                    phx-value-uuid={@profile.uuid}
                    phx-value-bucket_uuid={row.bucket_uuid}
                    phx-target={@myself}
                    data-confirm={
                      gettext(
                        "Take this bucket out of the profile? Its files are copied to the profile's other buckets first, then deleted from this bucket. The bucket itself stays, and this profile no longer sends it files."
                      )
                    }
                  >
                    <.icon name="hero-x-mark" class="w-4 h-4" />
                  </button>
                </div>
              </form>
            </div>
          </div>

          <form
            :if={not_in(@profile, @buckets) != []}
            id={"#{@id}-add-#{@profile.uuid}"}
            phx-submit="add_bucket"
            phx-target={@myself}
            class="flex flex-wrap items-center gap-2 mt-2"
          >
            <input type="hidden" name="uuid" value={@profile.uuid} />
            <select name="bucket_uuid" class="select select-sm select-bordered">
              <option
                :for={{uuid, label} <- add_options(@profile, @buckets, @bucket_usage)}
                value={uuid}
              >
                {label}
              </option>
            </select>
            <button type="submit" class="btn btn-sm btn-outline">
              <.icon name="hero-plus" class="w-4 h-4" /> {gettext("Add bucket")}
            </button>
            <p
              :if={
                Enum.any?(
                  not_in(@profile, @buckets),
                  &(used_elsewhere(@bucket_usage, &1.uuid, @profile.uuid) != [])
                )
              }
              class="basis-full text-xs text-warning"
            >
              {gettext(
                "A bucket marked \"also in\" is already used by another profile. Adding it shares it: its on/off switch, size limit and keys apply to every profile that lists it."
              )}
            </p>
          </form>
        </div>
      </div>
    </div>
    """
  end
end
