defmodule PhoenixKit.Integration.GeneralReview.LanguagesConcurrencyTest do
  @moduledoc """
  A language change reads the stored configuration under the setting's row lock
  and writes it in the same transaction, so a change another admin commits while
  this one waits is kept, not overwritten by a list read before it. Separate
  database sessions, real commits, no sandbox.
  """
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKit.API.KeyTestSupport
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Settings.History
  alias PhoenixKit.Settings.Setting
  alias PhoenixKit.Test.Repo

  @moduletag :integration
  @key "languages_config"

  setup do
    Sandbox.mode(Repo, :auto)
    before = Repo.one(from(s in Setting, where: s.key == ^@key))
    enabled_before = Repo.one(from(s in Setting, where: s.key == "languages_enabled"))

    config = %{
      "languages" => [
        %{"code" => "en-US", "name" => "English", "is_default" => true, "is_enabled" => true}
      ]
    }

    {:ok, _} =
      PhoenixKit.Settings.update_json_setting_with_module(@key, config, "languages",
        history: false
      )

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)

      case before do
        nil ->
          Repo.delete_all(from(s in Setting, where: s.key == ^@key))

        %Setting{value_json: json} ->
          Repo.update_all(from(s in Setting, where: s.key == ^@key), set: [value_json: json])
      end

      case enabled_before do
        nil ->
          Repo.delete_all(from(s in Setting, where: s.key == "languages_enabled"))

        %Setting{value: value} ->
          Repo.update_all(from(s in Setting, where: s.key == "languages_enabled"),
            set: [value: value]
          )
      end

      PhoenixKit.Cache.clear(:settings)

      Repo.delete_all(
        from(e in PhoenixKit.Activity.Entry,
          where: e.action == "setting.changed" and fragment("?->>'key' = ?", e.metadata, ^@key)
        )
      )

      Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  test "a language added while another admin's change is in flight keeps both" do
    parent = self()

    holder =
      spawn_link(fn ->
        Repo.transaction(fn ->
          %Setting{value_json: json} = row = History.lock_current(@key)
          send(parent, :locked)

          receive do
            :write -> :ok
          end

          french = %{"code" => "fr-FR", "name" => "French", "is_default" => false}
          added = Map.update!(json, "languages", &(&1 ++ [Map.put(french, "is_enabled", true)]))
          row |> Ecto.Changeset.change(value_json: added) |> Repo.update!()
        end)

        send(parent, :committed)
      end)

    assert_receive :locked, 5_000
    task = Task.async(fn -> Languages.add_language("de-DE") end)

    # The second admin's change is waiting on the row lock.
    assert Task.yield(task, 500) == nil

    send(holder, :write)
    assert_receive :committed, 5_000
    assert {:ok, config} = Task.await(task, 10_000)

    codes = Enum.map(config["languages"], & &1["code"])
    assert codes == ["en-US", "fr-FR", "de-DE"]

    stored = Repo.one(from(s in Setting, where: s.key == ^@key, select: s.value_json))
    assert Enum.map(stored["languages"], & &1["code"]) == ["en-US", "fr-FR", "de-DE"]
  end

  test "switching languages on while another admin's change is in flight keeps it" do
    parent = self()

    holder =
      spawn_link(fn ->
        Repo.transaction(fn ->
          %Setting{value_json: json} = row = History.lock_current(@key)
          send(parent, :locked)

          receive do
            :write -> :ok
          end

          french = %{"code" => "fr-FR", "name" => "French", "is_default" => false}
          added = Map.update!(json, "languages", &(&1 ++ [Map.put(french, "is_enabled", true)]))
          row |> Ecto.Changeset.change(value_json: added) |> Repo.update!()
        end)

        send(parent, :committed)
      end)

    assert_receive :locked, 5_000
    task = Task.async(fn -> Languages.enable_system() end)
    Process.sleep(300)

    send(holder, :write)
    assert_receive :committed, 5_000
    assert {:ok, config} = Task.await(task, 10_000)

    assert Enum.map(config["languages"], & &1["code"]) == ["en-US", "fr-FR"]

    stored = Repo.one(from(s in Setting, where: s.key == ^@key, select: s.value_json))
    assert Enum.map(stored["languages"], & &1["code"]) == ["en-US", "fr-FR"]
  end

  test "a language change records the admin who made it" do
    user = KeyTestSupport.register_user!()

    on_exit(fn ->
      Repo.delete_all(from(u in PhoenixKit.Users.Auth.User, where: u.uuid == ^user.uuid))
    end)

    assert {:ok, _} = Languages.add_language("de-DE", actor_uuid: user.uuid, source: "settings")

    entry =
      Repo.one(
        from(e in PhoenixKit.Activity.Entry,
          where: e.action == "setting.changed" and fragment("?->>'key' = ?", e.metadata, ^@key),
          order_by: [desc: e.inserted_at],
          limit: 1
        )
      )

    assert entry.actor_uuid == user.uuid
    assert entry.metadata["source"] == "settings"
  end

  test "set_primary_language/2 does not recurse when the settings cache holds a stale :not_found" do
    start_supervised!(PhoenixKit.Cache.Registry)
    start_supervised!({PhoenixKit.Cache, name: :settings})

    # Prime the ETS cache with `:not_found` while Postgres already has a stored
    # `languages_config` (simulating another node creating it before PubSub arrives).
    PhoenixKit.Cache.put(:settings, "setting:json:#{@key}", :not_found)

    assert {:ok, config} = Languages.set_primary_language("de-DE")
    assert Enum.any?(config["languages"], &(&1["code"] == "de-DE" and &1["is_default"]))
  end
end
