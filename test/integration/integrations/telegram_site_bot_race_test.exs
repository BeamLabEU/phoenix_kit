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
    # Callbacks run last-registered first: this one is registered before anything
    # can fail, so the sandbox goes back to manual in any case.
    on_exit(fn -> Sandbox.mode(Repo, :manual) end)
    Sandbox.mode(Repo, :auto)
    before = Repo.one(from(s in Setting, where: s.key == ^@key))

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)
      Repo.delete_all(from(s in Setting, where: s.key == ^@key))
      if before, do: Repo.insert!(Ecto.put_meta(before, state: :built))

      Repo.delete_all(
        from(e in Entry,
          where: e.action == "setting.changed" and fragment("?->>'key' = ?", e.metadata, ^@key)
        )
      )

      PhoenixKit.Cache.clear(:settings)
    end)

    name = "race bot #{System.unique_integer([:positive])}"
    {:ok, %{uuid: bot}} = Integrations.add_connection("telegram", name)

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)
      Repo.delete_all(from(s in Setting, where: s.key == ^bot))
      Repo.delete_all(from(e in Entry, where: e.resource_uuid == ^bot))
    end)

    %{bot: bot}
  end

  # Sessions waiting for a row lock on the settings table.
  defp blocked_sessions do
    Repo.one(
      from(a in fragment("pg_stat_activity"),
        where: fragment("?.datname = current_database()", a),
        where: fragment("?.wait_event_type = 'Lock'", a),
        where: fragment("?.query LIKE '%phoenix_kit_settings%'", a),
        select: count()
      )
    )
  end

  defp await_blocked(tries \\ 500)

  defp await_blocked(0), do: flunk("the choice never reached the row the holder has locked")

  defp await_blocked(tries) do
    if blocked_sessions() >= 1 do
      :ok
    else
      Process.sleep(10)
      await_blocked(tries - 1)
    end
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

    # The choice has reached the locked row and is waiting for it.
    await_blocked()

    send(holder, :write)
    assert_receive :committed, 5_000
    assert Task.await(task, 10_000) == :ok

    assert Repo.one(from(s in Setting, where: s.key == ^@key, select: s.value)) == bot
  end
end
