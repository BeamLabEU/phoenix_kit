defmodule PhoenixKit.Migrations.Postgres.V240Test do
  @moduledoc """
  V240's `phoenix_kit_console_agent_links`, run as the real SQL: present with its indexes,
  a rollback and a re-run, the connection's lock_timeout left alone, and the manifest
  leaving it out: the table is `phoenix_kit_console`'s now (`ModuleOwnedTables.handed_over/0`),
  so the doctor and repair no longer check it as core's.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V240
  alias PhoenixKit.Test.Repo

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp table? do
    query("""
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'phoenix_kit_console_agent_links'
    """) != []
  end

  defp indexes do
    query("""
    SELECT indexname FROM pg_indexes
    WHERE schemaname = 'public' AND tablename = 'phoenix_kit_console_agent_links'
    ORDER BY indexname
    """)
    |> List.flatten()
  end

  test "the chain is at 240 or later, with the table and its indexes" do
    assert String.to_integer(marker()) >= 240
    assert table?()

    assert indexes() == [
             "phoenix_kit_console_agent_links_console_link_id_index",
             "phoenix_kit_console_agent_links_pkey",
             "phoenix_kit_console_agent_links_state_hash_index",
             "phoenix_kit_console_agent_links_status_index"
           ]
  end

  test "rolls back, forward, and again without change" do
    run(V240.down_statements("public"))
    refute table?()
    assert marker() == "239"

    run(V240.down_statements("public"))
    refute table?()

    run(V240.up_statements("public"))
    assert table?()
    assert marker() == "240"

    run(V240.up_statements("public"))
    assert table?()
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")

    run(V240.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")

    run(V240.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  test "the manifest leaves the handed-over table out, but still counts it as created" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)
    refute Enum.any?(ids, &String.contains?(&1, "phoenix_kit_console_agent_links"))
    assert "phoenix_kit_console_agent_links" in ExpectedSchema.created_table_names()
  end
end
