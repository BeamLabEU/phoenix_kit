defmodule PhoenixKit.Migrations.Postgres.V242Test do
  @moduledoc """
  V242's sitemap tables, run as the real SQL: present with their indexes, a
  rollback and a re-run, the connection's lock_timeout left alone, what the
  schema refuses, and the manifest declaring them.
  """
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.Migrations.ExpectedSchema
  alias PhoenixKit.Migrations.Postgres.V242
  alias PhoenixKit.Test.Repo

  @tables ~w(phoenix_kit_sitemap_blobs phoenix_kit_sitemap_files
             phoenix_kit_sitemap_generations phoenix_kit_sitemap_published)

  defp run(statements), do: Enum.each(statements, &Repo.query!/1)
  defp query(sql, params \\ []), do: Repo.query!(sql, params).rows

  defp marker do
    [[marker]] = query("SELECT obj_description('public.phoenix_kit'::regclass)")
    marker
  end

  defp tables do
    query("""
    SELECT table_name::text FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name LIKE 'phoenix_kit_sitemap_%'
    ORDER BY table_name
    """)
    |> List.flatten()
  end

  defp indexes do
    query("""
    SELECT indexname::text FROM pg_indexes
    WHERE schemaname = 'public' AND tablename LIKE 'phoenix_kit_sitemap_%'
    ORDER BY indexname
    """)
    |> List.flatten()
  end

  defp generation(status \\ "building") do
    [[uuid]] =
      query("INSERT INTO phoenix_kit_sitemap_generations (status) VALUES ($1) RETURNING uuid", [
        status
      ])

    uuid
  end

  defp blob(hash) do
    query(
      "INSERT INTO phoenix_kit_sitemap_blobs (content_hash, body, byte_size) VALUES ($1, $2, 1)",
      [hash, "x"]
    )
  end

  defp file(generation, hash, name \\ "sitemap.xml") do
    query(
      """
      INSERT INTO phoenix_kit_sitemap_files (generation_uuid, name, content_hash, byte_size)
      VALUES ($1, $2, $3, 1)
      """,
      [generation, name, hash]
    )
  end

  test "the chain is at 242 or later, with the tables and their indexes" do
    assert String.to_integer(marker()) >= 242
    assert tables() == @tables

    assert indexes() == [
             "phoenix_kit_sitemap_blobs_content_hash_index",
             "phoenix_kit_sitemap_blobs_pkey",
             "phoenix_kit_sitemap_files_content_hash_index",
             "phoenix_kit_sitemap_files_generation_host_name_index",
             "phoenix_kit_sitemap_files_pkey",
             "phoenix_kit_sitemap_generations_pkey",
             "phoenix_kit_sitemap_generations_status_index",
             "phoenix_kit_sitemap_published_generation_uuid_index",
             "phoenix_kit_sitemap_published_host_index",
             "phoenix_kit_sitemap_published_pkey"
           ]
  end

  test "rolls back, forward, and again without change" do
    run(V242.down_statements("public"))
    assert tables() == []
    assert marker() == "241"

    run(V242.down_statements("public"))
    assert tables() == []

    run(V242.up_statements("public"))
    assert tables() == @tables
    assert marker() == "242"

    run(V242.up_statements("public"))
    assert tables() == @tables
  end

  test "up and down leave the connection's lock_timeout as they found it" do
    %{rows: [[before]]} = Repo.query!("SHOW lock_timeout")

    run(V242.down_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")

    run(V242.up_statements("public"))
    assert %{rows: [[^before]]} = Repo.query!("SHOW lock_timeout")
  end

  test "blob bodies are stored out of line, uncompressed (they are gzip already)" do
    assert [["e"]] =
             query("""
             SELECT a.attstorage::text FROM pg_attribute a
             WHERE a.attrelid = 'public.phoenix_kit_sitemap_blobs'::regclass
               AND a.attname = 'body'
             """)
  end

  describe "what the schema refuses" do
    test "an unknown status" do
      assert_raise Postgrex.Error, ~r/phoenix_kit_sitemap_generations_status_check/, fn ->
        generation("done")
      end
    end

    test "a file without its blob, a second file of one name, deleting a used blob" do
      gen = generation()

      assert_raise Postgrex.Error, ~r/phoenix_kit_sitemap_files_content_hash_fkey/, fn ->
        file(gen, "missing")
      end

      blob("abc")
      file(gen, "abc")

      assert_raise Postgrex.Error, ~r/phoenix_kit_sitemap_files_generation_host_name_index/, fn ->
        file(gen, "abc")
      end

      assert_raise Postgrex.Error, ~r/phoenix_kit_sitemap_files_content_hash_fkey/, fn ->
        query("DELETE FROM phoenix_kit_sitemap_blobs WHERE content_hash = 'abc'")
      end
    end

    test "deleting a published generation; a deleted generation takes its files" do
      gen = generation("published")
      blob("def")
      file(gen, "def")

      query("INSERT INTO phoenix_kit_sitemap_published (host, generation_uuid) VALUES ('', $1)", [
        gen
      ])

      assert_raise Postgrex.Error, ~r/phoenix_kit_sitemap_published_generation_uuid_fkey/, fn ->
        query("DELETE FROM phoenix_kit_sitemap_generations WHERE uuid = $1", [gen])
      end

      query("DELETE FROM phoenix_kit_sitemap_published")
      query("DELETE FROM phoenix_kit_sitemap_generations WHERE uuid = $1", [gen])
      assert [[0]] = query("SELECT count(*)::int FROM phoenix_kit_sitemap_files")
    end
  end

  test "the manifest declares the tables, the unique indexes and the checks" do
    ids = "public" |> ExpectedSchema.objects() |> Enum.map(& &1.id)

    for id <-
          Enum.map(@tables, &"table:#{&1}") ++
            [
              "index:phoenix_kit_sitemap_blobs_content_hash_index",
              "index:phoenix_kit_sitemap_files_generation_host_name_index",
              "index:phoenix_kit_sitemap_published_host_index",
              "constraint:phoenix_kit_sitemap_generations.phoenix_kit_sitemap_generations_status_check"
            ] do
      assert id in ids
    end
  end
end
