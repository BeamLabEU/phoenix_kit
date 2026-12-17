defmodule PhoenixKit.Migrations.Postgres.V241Test do
  @moduledoc """
  V241's `phoenix_kit_account_links` and `phoenix_kit_relationship_types.mutual`, run as
  the real SQL: present with their indexes and checks, a rollback and a re-run, what a
  rollback removes, the connection's lock_timeout left alone, and the manifest declaring
  them.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V241
  alias PhoenixKit.Test.ManagedOrganizationFixtures, as: Fixtures
  alias PhoenixKit.Test.Repo
  alias PhoenixKit.Users.RelationshipType

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp table? do
    query("""
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'phoenix_kit_account_links'
    """) != []
  end

  defp mutual_column? do
    query("""
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'phoenix_kit_relationship_types'
      AND column_name = 'mutual'
    """) != []
  end

  defp indexes do
    query("""
    SELECT indexname FROM pg_indexes
    WHERE schemaname = 'public' AND tablename = 'phoenix_kit_account_links'
    ORDER BY indexname
    """)
    |> List.flatten()
  end

  defp insert_type(key, attrs) do
    query(
      """
      INSERT INTO phoenix_kit_relationship_types (key, from_kind, to_kind, can_act, mutual)
      VALUES ($1, $2, $3, $4, $5) RETURNING uuid
      """,
      [key, attrs.from, attrs.to, attrs.can_act, attrs.mutual]
    )
    |> hd()
    |> hd()
  end

  defp insert_link(from, to, type, ended_at \\ nil) do
    query(
      """
      INSERT INTO phoenix_kit_account_links (from_uuid, to_uuid, relationship_type_uuid, ended_at)
      VALUES ($1, $2, $3, $4)
      """,
      [Ecto.UUID.dump!(from), Ecto.UUID.dump!(to), type, ended_at]
    )
  end

  test "the chain is at 241 or later, with the table, its indexes and the column" do
    assert String.to_integer(marker()) >= 241
    assert table?()
    assert mutual_column?()

    assert indexes() == [
             "phoenix_kit_account_links_from_index",
             "phoenix_kit_account_links_live_index",
             "phoenix_kit_account_links_pkey",
             "phoenix_kit_account_links_to_index",
             "phoenix_kit_account_links_type_index"
           ]
  end

  test "rolls back, forward, and again without change" do
    run(V241.down_statements("public"))
    refute table?()
    refute mutual_column?()
    assert marker() == "240"

    run(V241.down_statements("public"))
    refute table?()

    run(V241.up_statements("public"))
    assert table?()
    assert mutual_column?()
    assert marker() == "241"

    run(V241.up_statements("public"))
    assert table?()
  end

  test "a rollback removes the types that do not act and keeps the built-in ones" do
    insert_type("partner", %{
      from: "organization",
      to: "organization",
      can_act: false,
      mutual: true
    })

    run(V241.down_statements("public"))

    assert [["manager"], ["staff"]] =
             query("SELECT key FROM phoenix_kit_relationship_types ORDER BY key")
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")

    run(V241.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")

    run(V241.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  describe "what the schema refuses" do
    test "a mutual type that acts, or that joins two kinds" do
      assert_raise Postgrex.Error, ~r/phoenix_kit_relationship_types_mutual_check/, fn ->
        insert_type("m1", %{from: "person", to: "organization", can_act: true, mutual: true})
      end

      assert_raise Postgrex.Error, ~r/phoenix_kit_relationship_types_mutual_check/, fn ->
        insert_type("m2", %{from: "person", to: "organization", can_act: false, mutual: true})
      end
    end

    test "a link to itself, a second live link, and deleting a type that has a link" do
      a = Fixtures.organization()
      b = Fixtures.organization()

      type =
        insert_type("client_of", %{
          from: "organization",
          to: "organization",
          can_act: false,
          mutual: false
        })

      assert_raise Postgrex.Error, ~r/phoenix_kit_account_links_not_self_check/, fn ->
        insert_link(a.uuid, a.uuid, type)
      end

      # An ended link leaves room for a new live one; two live ones do not fit.
      insert_link(a.uuid, b.uuid, type, ~N[2026-01-01 00:00:00])
      insert_link(a.uuid, b.uuid, type)

      assert_raise Postgrex.Error, ~r/phoenix_kit_account_links_live_index/, fn ->
        insert_link(a.uuid, b.uuid, type)
      end

      assert_raise Postgrex.Error, ~r/pk_account_links_relationship_type_fkey/, fn ->
        query("DELETE FROM phoenix_kit_relationship_types WHERE uuid = $1", [type])
      end
    end

    test "a deleted account takes its links with it" do
      a = Fixtures.organization()
      b = Fixtures.organization()

      type =
        insert_type("client_of", %{
          from: "organization",
          to: "organization",
          can_act: false,
          mutual: false
        })

      insert_link(a.uuid, b.uuid, type)

      Repo.delete!(b)
      assert [[0]] = query("SELECT count(*)::int FROM phoenix_kit_account_links")
    end
  end

  test "the schema's default matches the migration's" do
    assert %RelationshipType{}.mutual == false
  end

  test "the manifest declares the table, the column and both checks" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)

    for id <- [
          "table:phoenix_kit_account_links",
          "column:phoenix_kit_relationship_types.mutual",
          "index:phoenix_kit_account_links_live_index",
          "constraint:phoenix_kit_account_links.phoenix_kit_account_links_not_self_check",
          "constraint:phoenix_kit_relationship_types.phoenix_kit_relationship_types_mutual_check"
        ] do
      assert id in ids
    end
  end
end
