defmodule PhoenixKit.Users.MemberInvitationConcurrencyTest do
  @moduledoc """
  A member invitation withdrawn while it is being accepted: the acceptance
  waits for the withdrawal and then sees it. Real connections, as in
  `ManagerInvitationConcurrencyTest`.
  """
  use ExUnit.Case, async: false
  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: F
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Invitations
  alias PhoenixKit.Users.OrganizationInvitation
  alias PhoenixKit.Users.Referrals

  @moduletag :integration
  @moduletag timeout: 30_000

  setup do
    Sandbox.mode(Repo, :auto)
    start_supervised!({Task.Supervisor, name: PhoenixKit.TaskSupervisor})
    {_actor, admin} = F.admin_actor()
    org = F.organization(%{organization_name: "Race AS", managed_by_members: false})
    person = F.person()
    {:ok, invitation, _} = Invitations.create_invitation(org, person.email, admin)
    ids = Enum.map([admin, org, person], & &1.uuid)

    on_exit(fn ->
      if supervisor = Process.whereis(PhoenixKit.TaskSupervisor),
        do:
          Enum.each(
            Task.Supervisor.children(supervisor),
            &Task.Supervisor.terminate_child(supervisor, &1)
          )

      Sandbox.mode(Repo, :auto)
      Repo.delete_all(from(u in User, where: u.uuid in ^ids))
      Sandbox.mode(Repo, :manual)
    end)

    %{person: person, invitation: invitation}
  end

  for withdrawal <- [:cancel, :decline] do
    test "acceptance waiting for a #{withdrawal} writes no tie", s do
      first = hold(fn -> withdraw(unquote(withdrawal), s) end)

      second =
        blocked(fn -> Invitations.accept_invitation_by_uuid(s.invitation.uuid, s.person) end)

      release(first)
      assert {:error, :not_pending} = Task.await(second, 5_000)
      assert Repo.get!(User, s.person.uuid).organization_uuid == nil
      refute Referrals.marked_satisfied?(Repo.get!(User, s.person.uuid))
      refute Repo.get!(OrganizationInvitation, s.invitation.uuid).status == :accepted
    end

    test "#{withdrawal} waiting for acceptance preserves the accepted invitation", s do
      first = hold(fn -> Invitations.accept_invitation_by_uuid(s.invitation.uuid, s.person) end)
      second = blocked(fn -> withdraw(unquote(withdrawal), s) end)
      release(first)

      assert {:error, :not_pending} = Task.await(second, 5_000)
      assert Repo.get!(OrganizationInvitation, s.invitation.uuid).status == :accepted
      assert Repo.get!(User, s.person.uuid).organization_uuid == s.invitation.organization_uuid
    end
  end

  defp withdraw(:cancel, s), do: Invitations.cancel_invitation(s.invitation.uuid)

  defp withdraw(:decline, s),
    do: Invitations.decline_invitation_by_uuid(s.invitation.uuid, s.person)

  defp hold(fun) do
    parent = self()

    task =
      task(fn ->
        Repo.transaction(fn ->
          result = fun.()
          send(parent, {:held, self(), result})

          receive do
            :commit -> result
          after
            10_000 -> Repo.rollback(:barrier_timeout)
          end
        end)
      end)

    assert_receive {:held, pid, {:ok, _}}, 5_000
    {task, pid}
  end

  defp blocked(fun) do
    parent = self()

    task =
      task(fn ->
        Repo.checkout(fn ->
          %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:backend, backend})
          fun.()
        end)
      end)

    assert_receive {:backend, backend}, 2_000
    assert_blocked(backend)
    task
  end

  defp release({task, pid}) do
    send(pid, :commit)
    assert {:ok, _} = Task.await(task, 5_000)
  end

  defp task(fun), do: Task.Supervisor.async_nolink(PhoenixKit.TaskSupervisor, fun)

  defp assert_blocked(backend, remaining \\ 200)
  defp assert_blocked(_backend, 0), do: flunk("the acceptance never waited")

  defp assert_blocked(backend, remaining) do
    case Repo.query!("SELECT cardinality(pg_blocking_pids($1))", [backend]) do
      %{rows: [[n]]} when n > 0 ->
        :ok

      _ ->
        Process.sleep(10)
        assert_blocked(backend, remaining - 1)
    end
  end
end
