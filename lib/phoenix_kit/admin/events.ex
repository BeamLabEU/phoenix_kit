defmodule PhoenixKit.Admin.Events do
  @moduledoc """
  PubSub event broadcasting for PhoenixKit admin panels.

  This module provides functions to broadcast changes in users, roles, sessions, and
  dashboard statistics to all connected admin interfaces.

  ## Topics

  - `phoenix_kit:admin:users` - User changes (creation, updates, role changes)
  - `phoenix_kit:admin:roles` - Role changes (creation, updates, deletion)
  - `phoenix_kit:admin:sessions` - Session changes (creation, revocation)
  - `phoenix_kit:admin:presence` - Anonymous and authenticated session presence
  - `phoenix_kit:admin:stats` - Dashboard statistics updates
  - `phoenix_kit:admin:modules` - Module enable/disable changes

  ## Events

  ### User Events
  - `{:user_created, user}` - New user registered
  - `{:user_updated, user}` - User profile/status updated
  - `{:user_confirmed, user}` - User email confirmed
  - `{:email_proven, user, %{method: method, at: datetime}}` - The holder of the account
    proved its email address (`PhoenixKit.Users.Auth.email_proven?/2`); sent on every new
    proof, so a magic-link sign-in sends it again. A subscriber that acts on it reads the
    user again and asks `email_proven?/2`. Also sent on the account's own topic
    (`user_email_proof_topic/1`)
  - `{:user_unconfirmed, user}` - User email unconfirmed
  - `{:user_role_assigned, user, role_name}` - Role assigned to user
  - `{:user_role_removed, user, role_name}` - Role removed from user
  - `{:user_roles_synced, user, new_roles}` - User roles synchronized

  ### Role Events
  - `{:role_created, role}` - New role created
  - `{:role_updated, role}` - Role updated
  - `{:role_deleted, role}` - Role deleted

  ### Session Events
  - `{:session_created, user, token_info}` - New session created
  - `{:session_revoked, token_uuid}` - Session revoked
  - `{:user_sessions_revoked, user_uuid, count}` - All user sessions revoked
  - `{:sessions_stats_updated, stats}` - Session statistics updated

  ### Presence Events
  - `{:anonymous_session_connected, session_id, session_info}` - Anonymous visitor connected
  - `{:anonymous_session_disconnected, session_id}` - Anonymous visitor disconnected
  - `{:user_session_connected, user_uuid, session_info}` - Authenticated user connected
  - `{:user_session_disconnected, user_uuid, session_id}` - Authenticated user disconnected
  - `{:presence_stats_updated, stats}` - Real-time presence statistics updated

  ### Statistics Events
  - `{:stats_updated, stats}` - Dashboard statistics updated

  ## Examples

      # Broadcast user creation
      PhoenixKit.Admin.Events.broadcast_user_created(user)

      # Broadcast role assignment
      PhoenixKit.Admin.Events.broadcast_user_role_assigned(user, "Admin")

      # Broadcast statistics update
      PhoenixKit.Admin.Events.broadcast_stats_updated()
  """

  alias PhoenixKit.PubSub.Manager
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Users.ScopeNotifier
  alias PhoenixKit.Users.Sessions

  # Topic names
  @topic_users "phoenix_kit:admin:users"
  @topic_roles "phoenix_kit:admin:roles"
  @topic_sessions "phoenix_kit:admin:sessions"
  @topic_presence "phoenix_kit:admin:presence"
  @topic_stats "phoenix_kit:admin:stats"
  @topic_permissions "phoenix_kit:admin:permissions"
  @topic_modules "phoenix_kit:admin:modules"

  ## User Events

  @doc """
  Broadcasts user creation event to admin panels.
  """
  def broadcast_user_created(user) do
    broadcast(@topic_users, {:user_created, user})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts user update event to admin panels.
  """
  def broadcast_user_updated(user) do
    broadcast(@topic_users, {:user_updated, without_session_fields(user)})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts that the holder of an account proved its email address: to the users topic,
  for a process that acts on any account's proof, and to the account's own topic
  (`user_email_proof_topic/1`), for a page that waits for one.

  Called inside a transaction of the caller's, it fires before the commit: a subscriber
  that reads the user at once may still see the row as it was.
  """
  def broadcast_email_proven(user, %{method: _, at: _} = proof) do
    message = {:email_proven, without_session_fields(user), proof}
    broadcast(@topic_users, message)
    broadcast(user_email_proof_topic(user.uuid), message)
  end

  @doc """
  Topic carrying only one user's `{:email_proven, …}`, so a user's own page need not
  subscribe to the site-wide users feed (as `user_confirmation_topic/1`).
  """
  @spec user_email_proof_topic(binary()) :: String.t()
  def user_email_proof_topic(user_uuid) when is_binary(user_uuid),
    do: "phoenix_kit:user_email_proven:#{user_uuid}"

  @doc """
  Subscribes to `user_email_proof_topic/1` for one user.
  """
  @spec subscribe_to_email_proof(binary()) :: :ok | {:error, term()}
  def subscribe_to_email_proof(user_uuid) when is_binary(user_uuid),
    do: Manager.subscribe(user_email_proof_topic(user_uuid))

  # Fields only a session loader fills never go into a shared broadcast.
  defp without_session_fields(%User{} = user) do
    %{
      user
      | active_role_uuid: nil,
        acting_user_uuid: nil,
        acting_session_uuid: nil,
        organization_manager_uuid: nil
    }
  end

  defp without_session_fields(other), do: other

  @doc """
  Broadcasts user role assignment event to admin panels.
  """
  def broadcast_user_role_assigned(user, role_name) do
    broadcast(@topic_users, {:user_role_assigned, user, role_name})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts user role removal event to admin panels.
  """
  def broadcast_user_role_removed(user, role_name) do
    broadcast(@topic_users, {:user_role_removed, user, role_name})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts user roles synchronization event to admin panels.
  """
  def broadcast_user_roles_synced(user, new_roles) do
    broadcast(@topic_users, {:user_roles_synced, user, new_roles})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts user confirmation event to admin panels.
  """
  def broadcast_user_confirmed(user) do
    broadcast(@topic_users, {:user_confirmed, user})
    broadcast(user_confirmation_topic(user.uuid), {:user_confirmed, user})
    # The account's own open pages: they re-read the user, so whatever they show
    # for an unconfirmed account (a "check your email" notice) goes away live.
    ScopeNotifier.broadcast_account_changed(user.uuid)
    maybe_broadcast_stats_updated()
  end

  @doc """
  Topic carrying only one user's confirmation.

  Lets an unconfirmed user's own parked page wait for its own event without
  subscribing to the site-wide admin users feed — which would put every other
  user's `%User{}` struct in a non-admin's mailbox, and fan every admin action
  out to every parked session.
  """
  @spec user_confirmation_topic(binary()) :: String.t()
  def user_confirmation_topic(user_uuid) when is_binary(user_uuid),
    do: "phoenix_kit:user_confirmed:#{user_uuid}"

  @doc """
  Subscribes to `user_confirmation_topic/1` for one user.
  """
  @spec subscribe_to_user_confirmation(binary()) :: :ok | {:error, term()}
  def subscribe_to_user_confirmation(user_uuid) when is_binary(user_uuid),
    do: Manager.subscribe(user_confirmation_topic(user_uuid))

  @doc """
  Broadcasts user unconfirmation event to admin panels.
  """
  def broadcast_user_unconfirmed(user) do
    broadcast(@topic_users, {:user_unconfirmed, user})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts user deletion event to admin panels.
  """
  def broadcast_user_deleted(user) do
    broadcast(@topic_users, {:user_deleted, user})
    maybe_broadcast_stats_updated()
  end

  ## Role Events

  @doc """
  Broadcasts role creation event to admin panels.
  """
  def broadcast_role_created(role) do
    broadcast(@topic_roles, {:role_created, role})
    maybe_broadcast_stats_updated()
  end

  @doc """
  Broadcasts role update event to admin panels.
  """
  def broadcast_role_updated(role) do
    broadcast(@topic_roles, {:role_updated, role})
  end

  @doc """
  Broadcasts role deletion event to admin panels.
  """
  def broadcast_role_deleted(role) do
    broadcast(@topic_roles, {:role_deleted, role})
    maybe_broadcast_stats_updated()
  end

  ## Session Events

  @doc """
  Broadcasts session creation event to admin panels.
  """
  def broadcast_session_created(user, token_info) do
    broadcast(@topic_sessions, {:session_created, user, token_info})
    broadcast_sessions_stats_updated()
  end

  @doc """
  Broadcasts session revocation event to admin panels.
  """
  def broadcast_session_revoked(token_uuid) do
    broadcast(@topic_sessions, {:session_revoked, token_uuid})
    broadcast_sessions_stats_updated()
  end

  @doc """
  Broadcasts user sessions revocation event to admin panels.
  """
  def broadcast_user_sessions_revoked(user_uuid, count) do
    broadcast(@topic_sessions, {:user_sessions_revoked, user_uuid, count})
    broadcast_sessions_stats_updated()
  end

  @doc """
  Broadcasts session statistics update event to admin panels.
  """
  def broadcast_sessions_stats_updated do
    stats = Sessions.get_session_stats()
    broadcast(@topic_sessions, {:sessions_stats_updated, stats})
  end

  ## Presence Events

  @doc """
  Broadcasts anonymous session connection event to admin panels.
  """
  def broadcast_anonymous_session_connected(session_id, session_info) do
    broadcast(@topic_presence, {:anonymous_session_connected, session_id, session_info})
  end

  @doc """
  Broadcasts anonymous session disconnection event to admin panels.
  """
  def broadcast_anonymous_session_disconnected(session_id) do
    broadcast(@topic_presence, {:anonymous_session_disconnected, session_id})
  end

  @doc """
  Broadcasts authenticated user session connection event to admin panels.
  """
  def broadcast_user_session_connected(user_uuid, session_info) do
    broadcast(@topic_presence, {:user_session_connected, user_uuid, session_info})
  end

  @doc """
  Broadcasts authenticated user session disconnection event to admin panels.
  """
  def broadcast_user_session_disconnected(user_uuid, session_id) do
    broadcast(@topic_presence, {:user_session_disconnected, user_uuid, session_id})
  end

  @doc """
  Broadcasts presence statistics update event to admin panels.
  """
  def broadcast_presence_stats_updated(stats) do
    broadcast(@topic_presence, {:presence_stats_updated, stats})
  end

  ## Statistics Events

  @doc """
  Broadcasts statistics update event to admin dashboard.
  """
  def broadcast_stats_updated do
    stats = Roles.get_extended_stats()
    broadcast(@topic_stats, {:stats_updated, stats})
  end

  ## Permission Events

  @doc """
  Broadcasts permission granted event to admin panels.
  """
  def broadcast_permission_granted(role_uuid, module_key) do
    broadcast(@topic_permissions, {:permission_granted, role_uuid, module_key})
  end

  @doc """
  Broadcasts permission revoked event to admin panels.
  """
  def broadcast_permission_revoked(role_uuid, module_key) do
    broadcast(@topic_permissions, {:permission_revoked, role_uuid, module_key})
  end

  @doc """
  Broadcasts permissions synced event to admin panels.
  """
  def broadcast_permissions_synced(role_uuid, module_keys) do
    broadcast(@topic_permissions, {:permissions_synced, role_uuid, module_keys})
  end

  ## Module Events

  @doc """
  Broadcasts module enabled event to admin panels.
  """
  def broadcast_module_enabled(module_key) do
    broadcast(@topic_modules, {:module_enabled, module_key})
  end

  @doc """
  Broadcasts module disabled event to admin panels.
  """
  def broadcast_module_disabled(module_key) do
    broadcast(@topic_modules, {:module_disabled, module_key})
  end

  ## Subscription Functions

  @doc """
  Subscribes to permission events for admin panels.
  """
  def subscribe_to_permissions do
    Manager.subscribe(@topic_permissions)
  end

  @doc """
  Subscribes to user events for admin panels.
  """
  def subscribe_to_users do
    Manager.subscribe(@topic_users)
  end

  @doc """
  Subscribes to role events for admin panels.
  """
  def subscribe_to_roles do
    Manager.subscribe(@topic_roles)
  end

  @doc """
  Subscribes to session events for admin panels.
  """
  def subscribe_to_sessions do
    Manager.subscribe(@topic_sessions)
  end

  @doc """
  Subscribes to presence events for admin panels.
  """
  def subscribe_to_presence do
    Manager.subscribe(@topic_presence)
  end

  @doc """
  Subscribes to statistics events for admin dashboard.
  """
  def subscribe_to_stats do
    Manager.subscribe(@topic_stats)
  end

  @doc """
  Subscribes to module events for admin panels.
  """
  def subscribe_to_modules do
    Manager.subscribe(@topic_modules)
  end

  ## Unsubscription Functions
  #
  # These three exist because a subscription can outlive the permission that
  # justified it: `/admin` is the landing page EVERY authenticated visitor can
  # reach, and an operator sitting on it whose rights are revoked mid-session
  # must stop receiving the operator feeds without a reload.
  #
  # There is no generic escape hatch for a caller to do this itself.
  # `Phoenix.PubSub.unsubscribe/2` needs the PubSub server name, and PhoenixKit
  # runs its OWN instance (`PhoenixKit.PubSub.Manager`, `:phoenix_kit_internal_pubsub`)
  # rather than the host's — the name and the topic strings are both private to
  # this layer. So the counterpart to a `subscribe_to_*/0` has to live here too.
  #
  # Only the three topics the dashboard overview joins are covered; add the
  # matching pair, not a bare `unsubscribe/1`, if another topic ever needs one.

  @doc """
  Unsubscribes from session events. Counterpart to `subscribe_to_sessions/0`.
  """
  @spec unsubscribe_from_sessions() :: :ok
  def unsubscribe_from_sessions do
    Manager.unsubscribe(@topic_sessions)
  end

  @doc """
  Unsubscribes from presence events. Counterpart to `subscribe_to_presence/0`.
  """
  @spec unsubscribe_from_presence() :: :ok
  def unsubscribe_from_presence do
    Manager.unsubscribe(@topic_presence)
  end

  @doc """
  Unsubscribes from statistics events. Counterpart to `subscribe_to_stats/0`.
  """
  @spec unsubscribe_from_stats() :: :ok
  def unsubscribe_from_stats do
    Manager.unsubscribe(@topic_stats)
  end

  @doc """
  Subscribes to all admin events.
  """
  def subscribe_to_all_admin_events do
    subscribe_to_users()
    subscribe_to_roles()
    subscribe_to_sessions()
    subscribe_to_presence()
    subscribe_to_stats()
    subscribe_to_permissions()
    subscribe_to_modules()
  end

  ## Private Functions

  defp broadcast(topic, message) do
    Manager.broadcast(topic, message)
  end

  # Safe version that doesn't crash if no repository configured
  defp maybe_broadcast_stats_updated do
    broadcast_stats_updated()
  rescue
    # No repository configured, skip stats
    RuntimeError -> :ok
    # Any other error, skip stats
    _ -> :ok
  end
end
