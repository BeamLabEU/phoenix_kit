defmodule PhoenixKit.Integrations.Telegram.SiteBotRaceTest do
  @moduledoc """
  Choosing the site bot while its removal is in flight: the choice waits for the
  row lock and is written over what the other session committed. Separate
  database sessions, real commits, no sandbox.
  """
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.Activity.Entry
  alias PhoenixKit.Integrations
  alias PhoenixKit.Integrations.Telegram.SiteBot
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Test.Repo

  @moduletag :integration
  @key "telegram_notifications_connection"

  setup do
    Sandbox.mode(Repo, :auto)
    before = Repo.one(from(s in Setting, where: s.key == ^@key))
    name = "race bot #{System.unique_integer([:positive])}"
    {:ok, %{uuid: bot}} = Integrations.add_connection("telegram", name)

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)
      Repo.delete_all(from(s in Setting, where: s.key in [^@key, ^bot]))
      if before, do: Repo.insert!(Ecto.put_meta(before, state: :built))

      Repo.delete_all(
        from(e in Entry,
          where:
            e.resource_uuid == ^bot or
              (e.action == "setting.changed" and fragment("?->>'key' = ?", e.metadata, ^@key))
        )
      )

      PhoenixKit.Cache.clear(:settings)
      Sandbox.mode(Repo, :manual)
    end)

    %{bot: bot}
  end

  test "a choice made while the same bot is being turned off stays", %{bot: bot} do
    {:ok, _} = Settings.update_setting(@key, bot, history: false)
    parent = self()

    holder =
      spawn_link(fn ->
        Repo.transaction(fn ->
          row = History.lock_current(@key)
          send(parent, :locked)

          receive do
            :write -> :ok
          end

          row |> Ecto.Changeset.change(value: "") |> Repo.update!()
        end)

        send(parent, :committed)
      end)

    assert_receive :locked, 5_000
    task = Task.async(fn -> SiteBot.select(bot) end)

    # The choice is waiting on the row lock.
    assert Task.yield(task, 500) == nil

    send(holder, :write)
    assert_receive :committed, 5_000
    assert Task.await(task, 10_000) == :ok

    assert Repo.one(from(s in Setting, where: s.key == ^@key, select: s.value)) == bot
  end
end
