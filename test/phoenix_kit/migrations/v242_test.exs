defmodule PhoenixKit.Migrations.Postgres.V242Test do
  @moduledoc """
  V242's `phoenix_kit_users.email_proof`, run as the real SQL: present and nullable with no
  default, a rollback and a re-run, the connection's lock_timeout left alone, and the
  manifest declaring it.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V242
  alias PhoenixKit.Test.Repo

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp column do
    query("""
    SELECT data_type, is_nullable, column_default FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'phoenix_kit_users'
      AND column_name = 'email_proof'
    """)
  end

  test "the chain is at 242 or later, with a nullable jsonb email_proof and no default" do
    assert String.to_integer(marker()) >= 242
    assert column() == [["jsonb", "YES", nil]]
  end

  test "rolls back, forward, and again without change" do
    run(V242.down_statements("public"))
    assert column() == []
    assert marker() == "241"

    run(V242.down_statements("public"))
    assert column() == []

    run(V242.up_statements("public"))
    assert column() == [["jsonb", "YES", nil]]
    assert marker() == "242"

    run(V242.up_statements("public"))
    assert column() == [["jsonb", "YES", nil]]
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")

    run(V242.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")

    run(V242.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  test "the manifest declares the column" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)
    assert "column:phoenix_kit_users.email_proof" in ids
  end
end
