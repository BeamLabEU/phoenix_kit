defmodule PhoenixKit.Integration.AutomaticDeletesOptInTest do
  @moduledoc """
  Every automatic delete in core is off until an admin switches it on: the
  daily workers run, and delete nothing, unless their `*_enabled` setting is
  `"true"`. A days value saved by an older settings form is not consent.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Activity
  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Notifications
  alias PhoenixKit.Notifications.Notification
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  defp old, do: DateTime.add(DateTime.utc_now(), -400 * 86_400, :second)

  defp user! do
    {:ok, user} =
      Auth.register_user(%{
        email: "opt-in-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  defp on!(key), do: {:ok, _} = Settings.update_setting(key, "true")

  describe "activity (activity_prune_enabled)" do
    setup do
      {:ok, entry} = Activity.log(%{action: "test.opt_in_prune"})
      Repo.update_all(from(e in Entry, where: e.uuid == ^entry.uuid), set: [inserted_at: old()])
      %{entry: entry}
    end

    test "off by default: the daily run deletes nothing, even with a days value saved", %{
      entry: entry
    } do
      {:ok, _} = Settings.update_setting("activity_retention_days", "30")
      assert :ok = Activity.PruneWorker.perform(%Oban.Job{})
      assert Repo.get(Entry, entry.uuid)
    end

    test "switched on: old entries go, permanent ones stay", %{entry: entry} do
      {:ok, kept} = Activity.log(%{action: "test.opt_in_kept", permanent: true})
      Repo.update_all(from(e in Entry, where: e.uuid == ^kept.uuid), set: [inserted_at: old()])

      on!("activity_prune_enabled")
      assert :ok = Activity.PruneWorker.perform(%Oban.Job{})
      refute Repo.get(Entry, entry.uuid)
      assert Repo.get(Entry, kept.uuid)
    end
  end

  describe "notifications (notifications_prune_enabled)" do
    setup do
      Settings.update_boolean_setting("notifications_enabled", true)
      user = user!()
      {:ok, %Notification{} = n} = Notifications.create(%{recipient_uuid: user.uuid, text: "Old"})

      Repo.update_all(from(x in Notification, where: x.uuid == ^n.uuid),
        set: [inserted_at: old()]
      )

      %{notification: n}
    end

    test "off by default: the daily run deletes nothing", %{notification: n} do
      {:ok, _} = Settings.update_setting("notifications_retention_days", "30")
      assert :ok = Notifications.PruneWorker.perform(%Oban.Job{})
      assert Repo.get(Notification, n.uuid)
    end

    test "the activity switch alone does not prune standalone notifications", %{
      notification: n
    } do
      on!("activity_prune_enabled")
      assert :ok = Notifications.PruneWorker.perform(%Oban.Job{})
      assert Repo.get(Notification, n.uuid)
    end

    test "switched on: old notifications go", %{notification: n} do
      on!("notifications_prune_enabled")
      assert :ok = Notifications.PruneWorker.perform(%Oban.Job{})
      refute Repo.get(Notification, n.uuid)
    end
  end
end
