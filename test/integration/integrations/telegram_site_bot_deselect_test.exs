defmodule PhoenixKit.Integrations.Telegram.SiteBotDeselectTest do
  @moduledoc """
  `SiteBot.deselect/2` turns delivery off only when the given bot is the chosen
  one, judged from the database under a row lock and never from the cache.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Integrations.Telegram.SiteBot
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  @key "telegram_notifications_connection"

  setup do
    start_supervised!(PhoenixKit.Cache.Registry)
    start_supervised!({PhoenixKit.Cache, name: :settings})
    %{chosen: Ecto.UUID.generate(), open: Ecto.UUID.generate()}
  end

  defp stored, do: Repo.get_by(Setting, key: @key).value

  test "the chosen bot is cleared and the history names who did it", %{chosen: chosen} do
    {:ok, _} = Settings.update_setting(@key, chosen)
    actor = Auth.get_user_by_email("seed-owner@phoenixkit.test").uuid

    assert SiteBot.deselect(chosen, actor_uuid: actor, source: "integrations") == :ok

    assert stored() in [nil, ""]
    assert SiteBot.connection_uuid() == nil
    assert Settings.get_setting_cached(@key) in [nil, ""]
    assert [newest | _] = History.list(@key)
    assert newest.actor_uuid == actor
    assert newest.metadata["from"] == chosen
    assert newest.metadata["to"] in [nil, ""]
  end

  test "another bot leaves the choice and the history alone", %{chosen: chosen, open: open} do
    {:ok, _} = Settings.update_setting(@key, chosen)
    before = length(History.list(@key))

    assert SiteBot.deselect(open) == :ok

    assert stored() == chosen
    assert length(History.list(@key)) == before
  end

  test "a cache that still names this bot does not decide", %{chosen: chosen, open: open} do
    {:ok, _} = Settings.update_setting(@key, chosen)
    PhoenixKit.Cache.put(:settings, @key, open)

    assert SiteBot.deselect(open) == :ok

    assert stored() == chosen
  end

  test "nothing chosen yet creates no row", %{open: open} do
    Repo.delete_all(from(s in Setting, where: s.key == @key))

    assert SiteBot.deselect(open) == :ok

    assert Repo.get_by(Setting, key: @key) == nil
  end
end
