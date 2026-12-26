defmodule PhoenixKit.Migrations.Postgres.V244Test do
  @moduledoc """
  V244's digest recipient table, run as the real SQL: present with its indexes,
  a rollback and a re-run, the connection's lock_timeout left alone, the
  cascades, and the manifest declaring it.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V244
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.Auth

  @table "phoenix_kit_activity_recipients"

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp table? do
    [[exists]] =
      query(
        "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = $1)",
        [@table]
      )

    exists
  end

  defp indexes do
    query(
      "SELECT indexname::text FROM pg_indexes WHERE schemaname = 'public' AND tablename = $1 ORDER BY indexname",
      [@table]
    )
    |> List.flatten()
  end

  defp user! do
    {:ok, user} =
      Auth.register_user(%{
        email: "v244-#{System.unique_integer([:positive])}@example.com",
        password: "ValidPassword123!"
      })

    user
  end

  defp entry! do
    {:ok, entry} = PhoenixKit.Activity.log(%{action: "test.v244"})
    entry
  end

  defp recipient!(entry, user, channel \\ "inapp") do
    query(
      "INSERT INTO phoenix_kit_activity_recipients (activity_uuid, user_uuid, channel) VALUES ($1::text::uuid, $2::text::uuid, $3)",
      [entry.uuid, user.uuid, channel]
    )
  end

  defp count, do: query("SELECT count(*)::int FROM phoenix_kit_activity_recipients")

  test "the chain is at 244 or later, with the table and its indexes" do
    assert String.to_integer(marker()) >= 244
    assert table?()

    assert indexes() == [
             "phoenix_kit_activity_recipients_pkey",
             "phoenix_kit_activity_recipients_unique_index",
             "phoenix_kit_activity_recipients_user_channel_index"
           ]
  end

  test "rolls back, forward, and again without change" do
    run(V244.down_statements("public"))
    refute table?()
    assert marker() == "243"

    run(V244.down_statements("public"))
    refute table?()

    run(V244.up_statements("public"))
    assert table?()
    assert marker() == "244"

    run(V244.up_statements("public"))
    assert table?()
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")
    run(V244.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
    run(V244.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  test "one row per entry, user and channel; rows go with the entry and with the user" do
    user = user!()
    entry = entry!()
    recipient!(entry, user)
    recipient!(entry, user, "email")

    assert_raise Postgrex.Error, ~r/phoenix_kit_activity_recipients_unique_index/, fn ->
      recipient!(entry, user)
    end

    query("DELETE FROM phoenix_kit_activities WHERE uuid = $1::text::uuid", [entry.uuid])
    assert count() == [[0]]

    other = entry!()
    recipient!(other, user)
    query("DELETE FROM phoenix_kit_users WHERE uuid = $1::text::uuid", [user.uuid])
    assert count() == [[0]]
  end

  test "the manifest declares the table and its indexes" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)

    for id <- [
          "table:#{@table}",
          "index:phoenix_kit_activity_recipients_unique_index",
          "index:phoenix_kit_activity_recipients_user_channel_index"
        ] do
      assert id in ids
    end
  end
end
