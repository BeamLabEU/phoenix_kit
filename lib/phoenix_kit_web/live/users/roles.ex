defmodule PhoenixKitWeb.Live.Users.Roles do
  @moduledoc """
  Role management LiveView for PhoenixKit admin panel.

  Provides interface for viewing and managing user roles and permissions.
  """
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.MultilangForm

  # Page and rows-per-page live in the query string, so a page of the list is
  # a real URL: shareable, reload-proof, and Back returns to the previous
  # page. Rows per page and Auto are remembered per person across the admin's
  # lists (`PhoenixKitWeb.PageSize`).
  use PhoenixKitWeb.Live.UrlState,
    params: [page: [default: 1, cast: :integer, min: 1]] ++ PhoenixKitWeb.PageSize.url_params()

  alias PhoenixKit.Admin.Events
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Permissions
  alias PhoenixKit.Users.{Role, Roles}

  def mount(_params, _session, socket) do
    # Attach locale hook for automatic locale handling

    # Subscribe to role events for live updates
    if connected?(socket) do
      Events.subscribe_to_roles()
      Events.subscribe_to_stats()
      Events.subscribe_to_permissions()
      Events.subscribe_to_modules()
    end

    # Load optimized role statistics once
    role_stats = load_role_statistics()

    # Get project title from settings
    project_title = Settings.get_project_title()

    # :page and :per_page are assigned from the query string by UrlState
    # before mount/3 runs; the list itself is loaded in handle_url_state/2.
    socket =
      socket
      |> assign(:roles, [])
      |> assign(:show_create_form, false)
      |> assign(:show_edit_form, false)
      |> assign(:create_role_form, nil)
      |> assign(:edit_role_form, nil)
      |> assign(:edit_role_changeset, nil)
      |> assign(:editing_role, nil)
      |> assign(:delete_confirmation, %{show: false})
      |> assign(:show_permissions_editor, false)
      |> assign(:permissions_role, nil)
      |> assign(:permissions_role_keys, MapSet.new())
      |> assign(:permissions_grantable_keys, MapSet.new())
      |> assign(:permissions_preserved_keys, MapSet.new())
      |> assign(:page_title, gettext("Role Management"))
      |> assign(:role_stats, role_stats)
      |> assign(:project_title, project_title)
      |> assign(:can_manage_permissions, false)
      |> mount_multilang()
      |> PhoenixKitWeb.PageSize.mount()

    {:ok, socket}
  end

  # The list is loaded here rather than in mount/3: UrlState calls this after
  # mount and on every change to the query string, so one code path serves the
  # first render, a shared link, and the Back button alike.
  #
  # Deliberately not annotated with @impl — a single @impl anywhere in a module
  # makes Elixir demand it on every other callback too, and this LiveView's
  # mount/handle_event/handle_info carry none.
  def handle_url_state(_state, socket), do: load_roles(socket)

  # Saved for the person and applied to every list (`PhoenixKitWeb.PageSize`);
  # the page goes back to 1, as page 7 of 10 rows is not page 7 of 100.
  def handle_event("change_per_page", params, socket),
    do: {:noreply, PhoenixKitWeb.PageSize.handle_change(params, socket)}

  # Role ORDER (`PhoenixKit.Users.ActiveRole`): a drop from the SortableGrid
  # hook sends this page's rows in their new order; the ids are re-checked
  # against the rows actually shown, so a stale or crafted payload can only
  # permute the roles on this page, never insert one.
  def handle_event("reorder_roles", %{"ordered_ids" => ids}, socket) when is_list(ids) do
    shown = Enum.map(socket.assigns.roles, & &1.uuid)
    ordered = Enum.filter(ids, &(&1 in shown))

    if Enum.sort(ordered) == Enum.sort(shown) do
      Roles.reorder_roles(page_order(socket, ordered))
      {:noreply, load_roles(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("reorder_roles", _params, socket), do: {:noreply, socket}

  def handle_event("move_role", %{"role_uuid" => uuid, "direction" => direction}, socket)
      when direction in ["up", "down"] do
    Roles.move_role(uuid, String.to_existing_atom(direction))
    {:noreply, load_roles(socket)}
  end

  def handle_event("move_role", _params, socket), do: {:noreply, socket}

  def handle_event("show_create_form", _params, socket) do
    form = to_form(Role.changeset(%Role{}, %{}))

    socket =
      socket
      |> assign(:show_create_form, true)
      |> assign(:create_role_form, form)

    {:noreply, socket}
  end

  def handle_event("show_edit_role", %{"role_uuid" => role_uuid}, socket) do
    role = find_role_by_uuid(socket.assigns.roles, role_uuid)

    if role && !role.is_system_role do
      socket =
        socket
        |> assign(:show_edit_form, true)
        |> assign(:editing_role, role)
        |> assign_edit_changeset(Role.update_changeset(Roles.hydrate(role), %{}))

      {:noreply, socket}
    else
      socket = put_flash(socket, :error, gettext("System roles cannot be edited"))
      {:noreply, socket}
    end
  end

  def handle_event("hide_form", _params, socket) do
    socket =
      socket
      |> assign(:show_create_form, false)
      |> assign(:show_edit_form, false)
      |> assign(:create_role_form, nil)
      |> assign(:edit_role_form, nil)
      |> assign(:editing_role, nil)

    {:noreply, socket}
  end

  def handle_event("validate_role", %{"role" => params}, socket) do
    changeset =
      socket.assigns.editing_role
      |> Roles.hydrate()
      |> Role.update_changeset(translated_params(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign_edit_changeset(socket, changeset)}
  end

  def handle_event("create_role", %{"role" => role_params}, socket) do
    case Roles.create_role(role_params) do
      {:ok, role} ->
        flash_msg =
          if can_manage_permissions?(socket),
            do:
              gettext(
                "Role \"%{role_name}\" created. Click Permissions to configure access.",
                role_name: Roles.display_name(role)
              ),
            else: gettext("Role created successfully")

        socket =
          socket
          |> put_flash(:info, flash_msg)
          |> assign(:show_create_form, false)
          |> assign(:create_role_form, nil)
          |> load_roles()

        {:noreply, socket}

      {:error, changeset} ->
        {:noreply, assign(socket, :create_role_form, to_form(changeset))}
    end
  end

  def handle_event("update_role", %{"role" => role_params}, socket) do
    editing_role = socket.assigns.editing_role

    if is_nil(editing_role) do
      {:noreply,
       socket
       |> put_flash(:error, gettext("Role no longer exists"))
       |> assign(:show_edit_form, false)
       |> assign(:edit_role_form, nil)
       |> assign(:editing_role, nil)}
    else
      case Roles.update_role(editing_role, translated_params(role_params, socket)) do
        {:ok, _role} ->
          socket =
            socket
            |> put_flash(:info, gettext("Role updated successfully"))
            |> assign(:show_edit_form, false)
            |> assign(:edit_role_form, nil)
            |> assign(:editing_role, nil)
            |> load_roles()

          {:noreply, socket}

        {:error, changeset} ->
          {:noreply, assign_edit_changeset(socket, changeset)}
      end
    end
  end

  # New events for confirmation modal
  def handle_event(
        "request_delete_role",
        %{"role_uuid" => role_uuid, "role_name" => role_name},
        socket
      ) do
    delete_confirmation = %{
      show: true,
      role_uuid: role_uuid,
      role_name: role_name
    }

    {:noreply, assign(socket, :delete_confirmation, delete_confirmation)}
  end

  def handle_event("cancel_delete", _params, socket) do
    {:noreply, assign(socket, :delete_confirmation, %{show: false})}
  end

  def handle_event("confirm_delete_role", _params, socket) do
    role_uuid = Map.get(socket.assigns.delete_confirmation, :role_uuid)

    if is_nil(role_uuid) do
      {:noreply, assign(socket, :delete_confirmation, %{show: false})}
    else
      # Close modal first
      socket = assign(socket, :delete_confirmation, %{show: false})

      # Execute the deletion
      handle_delete_role(role_uuid, socket)
    end
  end

  # Keep old handler for backward compatibility
  def handle_event("delete_role", %{"role_uuid" => role_uuid}, socket) do
    handle_delete_role(role_uuid, socket)
  end

  # --- Permission Editor Events ---

  def handle_event("show_permissions_editor", %{"role_uuid" => role_uuid}, socket) do
    if can_manage_permissions?(socket) do
      role = find_role_by_uuid(socket.assigns.roles, role_uuid)
      scope = socket.assigns[:phoenix_kit_current_scope]

      with true <- role != nil,
           :ok <- Permissions.can_edit_role_permissions?(scope, role) do
        {:noreply, open_permissions_editor(socket, role)}
      else
        {:error, reason} ->
          {:noreply,
           put_flash(socket, :error, Permissions.edit_role_permissions_error_message(reason))}

        false ->
          {:noreply, put_flash(socket, :error, gettext("Role not found"))}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("You don't have permission to manage permissions"))}
    end
  end

  def handle_event("hide_permissions_editor", _params, socket) do
    socket =
      socket
      |> assign(:show_permissions_editor, false)
      |> assign(:permissions_role, nil)
      |> assign(:permissions_role_keys, MapSet.new())
      |> assign(:permissions_grantable_keys, MapSet.new())
      |> assign(:permissions_preserved_keys, MapSet.new())

    {:noreply, socket}
  end

  def handle_event("toggle_permission", %{"key" => key}, socket) do
    if can_manage_permissions?(socket) do
      grantable = socket.assigns.permissions_grantable_keys
      keys = socket.assigns.permissions_role_keys

      cond do
        # Unchecking: drop the key and (for a base module key) the
        # sub-permissions it carries — a sub-key must not outlive its module.
        MapSet.member?(keys, key) and MapSet.member?(grantable, key) ->
          implied_subs = key |> Permissions.sub_permissions_for() |> Enum.map(& &1.key)
          new_keys = MapSet.difference(keys, MapSet.new([key | implied_subs]))
          {:noreply, assign(socket, :permissions_role_keys, new_keys)}

        # Checking: pull in the base key a sub-permission implies. The editor
        # must hold EVERY key the check implies, not just the clicked one —
        # otherwise holding only the sub would smuggle in a base grant.
        not MapSet.member?(keys, key) and
            MapSet.subset?(Permissions.expand_with_parents([key]), grantable) ->
          new_keys = MapSet.union(keys, Permissions.expand_with_parents([key]))
          {:noreply, assign(socket, :permissions_role_keys, new_keys)}

        true ->
          {:noreply,
           put_flash(socket, :error, gettext("You can only manage permissions you have"))}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("You don't have permission to manage permissions"))}
    end
  end

  def handle_event("grant_all_permissions", _params, socket) do
    if can_manage_permissions?(socket) do
      {:noreply,
       assign(socket, :permissions_role_keys, socket.assigns.permissions_grantable_keys)}
    else
      {:noreply,
       put_flash(socket, :error, gettext("You don't have permission to manage permissions"))}
    end
  end

  def handle_event("revoke_all_permissions", _params, socket) do
    if can_manage_permissions?(socket) do
      {:noreply, assign(socket, :permissions_role_keys, MapSet.new())}
    else
      {:noreply,
       put_flash(socket, :error, gettext("You don't have permission to manage permissions"))}
    end
  end

  def handle_event("save_permissions", _params, socket) do
    role = socket.assigns.permissions_role

    cond do
      is_nil(role) ->
        {:noreply, put_flash(socket, :error, gettext("No role selected"))}

      !can_manage_permissions?(socket) ->
        {:noreply,
         put_flash(socket, :error, gettext("You don't have permission to manage permissions"))}

      Permissions.can_edit_role_permissions?(socket.assigns[:phoenix_kit_current_scope], role) !=
          :ok ->
        {:noreply,
         put_flash(socket, :error, gettext("You cannot edit permissions for this role"))}

      true ->
        preserved = socket.assigns.permissions_preserved_keys
        editor_keys = socket.assigns.permissions_role_keys
        final_keys = MapSet.union(preserved, editor_keys) |> MapSet.to_list()

        scope = socket.assigns[:phoenix_kit_current_scope]
        granted_by_uuid = if scope, do: Scope.user_uuid(scope), else: nil

        case Permissions.set_permissions(role.uuid, final_keys, granted_by_uuid) do
          :ok ->
            socket =
              socket
              |> put_flash(
                :info,
                gettext("Permissions updated for %{role_name}",
                  role_name: Roles.display_name(role)
                )
              )
              |> assign(:show_permissions_editor, false)
              |> assign(:permissions_role, nil)
              |> assign(:permissions_role_keys, MapSet.new())
              |> assign(:permissions_grantable_keys, MapSet.new())
              |> assign(:permissions_preserved_keys, MapSet.new())

            {:noreply, socket}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, gettext("Failed to update permissions"))}
        end
    end
  end

  # Keep the old handler for backward compatibility and make it private
  defp handle_delete_role(role_uuid, socket) when is_binary(role_uuid) do
    role = find_role_by_uuid(socket.assigns.roles, role_uuid)

    if role && !role.is_system_role do
      # Only someone holding every key of the role may delete it (Owner always).
      case Roles.delete_role(role, actor: socket.assigns.phoenix_kit_current_user) do
        {:ok, _role} ->
          socket =
            socket
            |> put_flash(:info, gettext("Role deleted successfully"))
            |> load_roles()

          {:noreply, socket}

        {:error, :not_permitted} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             gettext("You can only delete a role whose permissions you hold yourself")
           )}

        {:error, :role_in_use} ->
          socket =
            put_flash(
              socket,
              :error,
              gettext("Cannot delete role: it is currently assigned to users")
            )

          {:noreply, socket}

        {:error, _changeset} ->
          socket = put_flash(socket, :error, gettext("Failed to delete role"))
          {:noreply, socket}
      end
    else
      socket = put_flash(socket, :error, gettext("System roles cannot be deleted"))
      {:noreply, socket}
    end
  end

  # The full order with this page's slice replaced by `ordered` — the list is
  # paginated, and a page must not be able to reorder roles it does not show.
  defp page_order(socket, ordered) do
    all = Roles.list_roles() |> Enum.map(& &1.uuid)
    offset = (socket.assigns.page - 1) * socket.assigns.per_page
    Enum.take(all, offset) ++ ordered ++ Enum.drop(all, offset + length(ordered))
  end

  defp assign_edit_changeset(socket, changeset) do
    socket
    |> assign(:edit_role_changeset, changeset)
    |> assign(:edit_role_form, to_form(changeset))
  end

  # Folds the language tabs into `data`. The role's `name` never comes from this form.
  defp translated_params(params, socket) do
    params
    |> Map.delete("name")
    |> merge_translatable_params(socket, ["label", "description"],
      changeset: socket.assigns.edit_role_changeset
    )
  end

  defp load_roles(socket) do
    %{roles: roles, total_count: total_count, total_pages: total_pages, page: page} =
      Roles.list_roles_paginated(page: socket.assigns.page, per_page: socket.assigns.per_page)

    scope = socket.assigns[:phoenix_kit_current_scope]

    uneditable_role_uuids =
      roles
      |> Enum.filter(fn role ->
        role.name == "Owner" or Permissions.can_edit_role_permissions?(scope, role) != :ok
      end)
      |> MapSet.new(fn role -> to_string(role.uuid) end)

    socket
    |> assign(:roles, roles)
    |> assign(:total_count, total_count)
    |> assign(:total_pages, total_pages)
    |> assign(:page, page)
    |> assign(:role_counts, Roles.count_roles())
    |> assign(:uneditable_role_uuids, uneditable_role_uuids)
    |> assign(:can_manage_permissions, can_manage_permissions?(socket))
  end

  # Load role statistics: count of users per role name
  defp load_role_statistics do
    Roles.list_roles()
    |> Map.new(fn role -> {role.name, Roles.count_users_with_role(role.name)} end)
  end

  # Optimized function using cached statistics
  ## Live Event Handlers

  def handle_info({:role_created, _role}, socket) do
    socket =
      socket
      |> load_roles()
      |> assign(:role_stats, load_role_statistics())

    {:noreply, socket}
  end

  def handle_info({:role_updated, _role}, socket) do
    socket =
      socket
      |> load_roles()
      |> assign(:role_stats, load_role_statistics())

    {:noreply, socket}
  end

  def handle_info({:role_deleted, role}, socket) do
    socket =
      socket
      |> close_modals_for_deleted_role(role)
      |> load_roles()
      |> assign(:role_stats, load_role_statistics())

    {:noreply, socket}
  end

  def handle_info({:stats_updated, _stats}, socket) do
    socket =
      socket
      |> assign(:role_stats, load_role_statistics())

    {:noreply, socket}
  end

  def handle_info({:permission_granted, role_uuid, _key}, socket) do
    {:noreply, refresh_permissions_if_editing(socket, role_uuid)}
  end

  def handle_info({:permission_revoked, role_uuid, _key}, socket) do
    {:noreply, refresh_permissions_if_editing(socket, role_uuid)}
  end

  def handle_info({:permissions_synced, role_uuid, _keys}, socket) do
    {:noreply, refresh_permissions_if_editing(socket, role_uuid)}
  end

  def handle_info({:module_enabled, _key}, socket) do
    {:noreply, refresh_permissions_if_editing_any(socket)}
  end

  def handle_info({:module_disabled, _key}, socket) do
    {:noreply, refresh_permissions_if_editing_any(socket)}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  # --- Helpers ---

  defp can_manage_permissions?(socket) do
    scope = socket.assigns[:phoenix_kit_current_scope]
    scope && Scope.has_module_access?(scope, "users")
  end

  defp grantable_keys(socket) do
    scope = socket.assigns[:phoenix_kit_current_scope]

    if scope && Scope.owner?(scope) do
      MapSet.new(Permissions.all_module_keys())
    else
      Scope.accessible_modules(scope)
    end
  end

  defp find_role_by_uuid(roles, uuid_str) when is_binary(uuid_str) do
    Enum.find(roles, &(to_string(&1.uuid) == uuid_str))
  end

  defp close_modals_for_deleted_role(socket, deleted_role) do
    socket
    |> then(fn s ->
      if s.assigns.show_permissions_editor &&
           s.assigns.permissions_role &&
           s.assigns.permissions_role.uuid == deleted_role.uuid do
        s
        |> assign(:show_permissions_editor, false)
        |> assign(:permissions_role, nil)
        |> assign(:permissions_role_keys, MapSet.new())
        |> assign(:permissions_grantable_keys, MapSet.new())
        |> assign(:permissions_preserved_keys, MapSet.new())
        |> put_flash(
          :info,
          gettext("Role \"%{role_name}\" was deleted",
            role_name: Roles.display_name(deleted_role)
          )
        )
      else
        s
      end
    end)
    |> then(fn s ->
      if s.assigns.editing_role && s.assigns.editing_role.uuid == deleted_role.uuid do
        s
        |> assign(:show_edit_form, false)
        |> assign(:edit_role_form, nil)
        |> assign(:editing_role, nil)
        |> put_flash(
          :info,
          gettext("Role \"%{role_name}\" was deleted",
            role_name: Roles.display_name(deleted_role)
          )
        )
      else
        s
      end
    end)
  end

  defp refresh_permissions_if_editing(socket, role_uuid) do
    role = socket.assigns[:permissions_role]

    if socket.assigns.show_permissions_editor && role &&
         to_string(role.uuid) == to_string(role_uuid) do
      reload_permission_editor_data(socket)
    else
      socket
    end
  end

  defp refresh_permissions_if_editing_any(socket) do
    if socket.assigns.show_permissions_editor && socket.assigns.permissions_role do
      reload_permission_editor_data(socket)
    else
      socket
    end
  end

  defp open_permissions_editor(socket, role) do
    case permission_editor_sets(socket, role) do
      {:ok, sets} ->
        socket
        |> assign(:show_permissions_editor, true)
        |> assign(:permissions_role, role)
        |> assign_permission_editor_sets(sets)

      :error ->
        put_flash(socket, :error, permissions_unreadable_message())
    end
  end

  # A failed read keeps what the editor already shows: an empty answer would
  # read as "this role holds nothing", and the next Save would then revoke
  # every key the role holds, the preserved ones included.
  defp reload_permission_editor_data(socket) do
    case permission_editor_sets(socket, socket.assigns.permissions_role) do
      {:ok, sets} -> assign_permission_editor_sets(socket, sets)
      :error -> put_flash(socket, :error, permissions_unreadable_message())
    end
  end

  defp permission_editor_sets(socket, role) do
    case Permissions.fetch_permissions_for_role(role.uuid) do
      {:ok, keys} ->
        current_keys = MapSet.new(keys)
        grantable = grantable_keys(socket)
        enabled = Permissions.enabled_module_keys()
        # Only show keys that are both grantable AND enabled
        displayable = MapSet.intersection(grantable, enabled)

        {:ok,
         %{
           displayable: displayable,
           checked: MapSet.intersection(current_keys, displayable),
           # Preserve: keys outside displayable set (not grantable OR disabled modules)
           preserved: MapSet.difference(current_keys, displayable)
         }}

      {:error, _reason} ->
        :error
    end
  end

  defp assign_permission_editor_sets(socket, sets) do
    socket
    |> assign(:permissions_grantable_keys, sets.displayable)
    |> assign(:permissions_role_keys, sets.checked)
    |> assign(:permissions_preserved_keys, sets.preserved)
  end

  defp permissions_unreadable_message do
    gettext("The role's permissions could not be read. Nothing was changed; try again.")
  end
end
