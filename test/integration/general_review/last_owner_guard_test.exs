defmodule PhoenixKit.Integration.GeneralReview.LastOwnerGuardTest do
  @moduledoc """
  Deactivating or deleting an Owner counts the remaining Owners under the same
  advisory lock role removal takes (`phoenix_kit_last_owner_guard`), so two
  Owners acting on each other at the same moment cannot both pass. Separate
  database sessions, real commits, no sandbox: a second session holds the lock
  and the deactivation or deletion must wait for it.
  """
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.API.KeyTestSupport
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.RoleAssignment
  alias PhoenixKit.Users.Roles

  @moduletag :integration

  setup do
    Sandbox.mode(Repo, :auto)
    first = KeyTestSupport.register_user!()
    second = KeyTestSupport.register_user!()

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)
      uuids = [first.uuid, second.uuid]

      Repo.delete_all(
        from(e in PhoenixKit.Activity.Entry,
          where: e.actor_uuid in ^uuids or e.target_uuid in ^uuids or e.resource_uuid in ^uuids
        )
      )

      Repo.delete_all(from(u in User, where: u.uuid in ^uuids))
      Sandbox.mode(Repo, :manual)
    end)

    make_owner(first)
    make_owner(second)

    %{first: Auth.get_user(first.uuid), second: Auth.get_user(second.uuid)}
  end

  # `Roles.assign_role/3` refuses the Owner role by design, so insert it.
  defp make_owner(user) do
    owner_role = Roles.get_role_by_name("Owner")

    {:ok, _} =
      %RoleAssignment{}
      |> RoleAssignment.changeset(%{user_uuid: user.uuid, role_uuid: owner_role.uuid})
      |> Repo.insert(on_conflict: :nothing, conflict_target: [:user_uuid, :role_uuid])
  end

  # Holds the guard in its own transaction until told to let go.
  defp hold_guard do
    parent = self()

    holder =
      spawn_link(fn ->
        Repo.transaction(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock(hashtext('phoenix_kit_last_owner_guard'))")
          send(parent, :guard_held)

          receive do
            :release -> :ok
          end
        end)

        send(parent, :guard_released)
      end)

    assert_receive :guard_held, 5_000
    holder
  end

  defp release(holder) do
    send(holder, :release)
    assert_receive :guard_released, 5_000
  end

  test "deactivating an Owner waits for the last-Owner lock", %{second: second} do
    holder = hold_guard()
    task = Task.async(fn -> Auth.update_user_status(second, %{"is_active" => false}) end)

    assert Task.yield(task, 500) == nil, "the deactivation did not wait for the guard"

    release(holder)
    assert {:ok, %User{is_active: false}} = Task.await(task, 10_000)
  end

  test "deleting an Owner waits for the last-Owner lock", %{first: first, second: second} do
    holder = hold_guard()

    task =
      Task.async(fn -> Auth.delete_user(second, %{current_user: first}) end)

    assert Task.yield(task, 500) == nil, "the deletion did not wait for the guard"

    release(holder)
    assert {:ok, _} = Task.await(task, 10_000)
    refute Repo.get(User, second.uuid)
  end
end
