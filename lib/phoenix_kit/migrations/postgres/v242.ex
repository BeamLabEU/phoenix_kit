defmodule PhoenixKit.Migrations.Postgres.V242 do
  @moduledoc """
  The sitemap's master copy in the database (`PhoenixKit.Modules.Sitemap.Store`).

  Plan: `dev_docs/plans/2026-12-22-sitemap-storage.md`.

    * **`phoenix_kit_sitemap_generations`** (new): one row per build. `status` is
      `building`, `published`, `superseded` or `failed`; a failed build keeps its
      `error` for the admin page. The v7 uuid orders the builds.
    * **`phoenix_kit_sitemap_blobs`** (new): the gzipped bytes of each distinct file,
      keyed by `content_hash` (sha256 of the uncompressed bytes), so a file that did not
      change between builds is stored once. `body` is `STORAGE EXTERNAL`: it is already
      compressed.
    * **`phoenix_kit_sitemap_files`** (new): the files of a generation, per host (`''`
      for the default set) and name, each pointing at its blob. `ON DELETE CASCADE` from
      the generation; `ON DELETE RESTRICT` towards the blob, so a blob in use cannot go.
    * **`phoenix_kit_sitemap_published`** (new): the published generation per host. Servers
      read this pointer, never the newest generation, which may be unfinished.

  Nothing is copied from the old files in the package directory: the first build after
  the upgrade writes the first generation.

  ## Locks

  Four new tables; nothing existing is touched. Every statement can be run again.

  ## Down

  Drops the four tables. Code older than this version writes its files to the package
  directory again and regenerates them on the first request.
  """
  use Ecto.Migration

  alias PhoenixKit.Migrations.Postgres.Helpers

  def up(opts) do
    prefix = Map.get(opts, :prefix, "public")
    Helpers.validate_prefix!(prefix)
    Helpers.ensure_uuid_v7_function(prefix)
    Enum.each(up_statements(prefix), &execute/1)
  end

  def down(opts) do
    opts |> Map.get(:prefix, "public") |> down_statements() |> Enum.each(&execute/1)
  end

  @doc false
  def up_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."
    id = Helpers.uuid_v7_call(prefix)

    [
      "SET lock_timeout = '5000ms'",
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_sitemap_generations (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        status varchar(20) NOT NULL DEFAULT 'building',
        url_count integer NOT NULL DEFAULT 0,
        file_count integer NOT NULL DEFAULT 0,
        error text,
        metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
        started_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        finished_at timestamp(0) without time zone,
        published_at timestamp(0) without time zone,
        superseded_at timestamp(0) without time zone,
        CONSTRAINT phoenix_kit_sitemap_generations_status_check
          CHECK (status IN ('building', 'published', 'superseded', 'failed'))
      )
      """,
      "CREATE INDEX IF NOT EXISTS phoenix_kit_sitemap_generations_status_index ON #{p}phoenix_kit_sitemap_generations (status)",
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_sitemap_blobs (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        content_hash varchar(64) NOT NULL,
        body bytea NOT NULL,
        byte_size bigint NOT NULL,
        inserted_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        touched_at timestamp(0) without time zone NOT NULL DEFAULT now()
      )
      """,
      "ALTER TABLE #{p}phoenix_kit_sitemap_blobs ALTER COLUMN body SET STORAGE EXTERNAL",
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_sitemap_blobs_content_hash_index ON #{p}phoenix_kit_sitemap_blobs (content_hash)",
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_sitemap_files (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        generation_uuid uuid NOT NULL,
        host varchar(255) NOT NULL DEFAULT '',
        name varchar(255) NOT NULL,
        content_hash varchar(64) NOT NULL,
        byte_size bigint NOT NULL,
        url_count integer NOT NULL DEFAULT 0,
        inserted_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        CONSTRAINT phoenix_kit_sitemap_files_generation_uuid_fkey
          FOREIGN KEY (generation_uuid)
          REFERENCES #{p}phoenix_kit_sitemap_generations(uuid) ON DELETE CASCADE,
        CONSTRAINT phoenix_kit_sitemap_files_content_hash_fkey
          FOREIGN KEY (content_hash)
          REFERENCES #{p}phoenix_kit_sitemap_blobs(content_hash) ON DELETE RESTRICT
      )
      """,
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_sitemap_files_generation_host_name_index ON #{p}phoenix_kit_sitemap_files (generation_uuid, host, name)",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_sitemap_files_content_hash_index ON #{p}phoenix_kit_sitemap_files (content_hash)",
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_sitemap_published (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        host varchar(255) NOT NULL,
        generation_uuid uuid NOT NULL,
        published_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        CONSTRAINT phoenix_kit_sitemap_published_generation_uuid_fkey
          FOREIGN KEY (generation_uuid)
          REFERENCES #{p}phoenix_kit_sitemap_generations(uuid) ON DELETE RESTRICT
      )
      """,
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_sitemap_published_host_index ON #{p}phoenix_kit_sitemap_published (host)",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_sitemap_published_generation_uuid_index ON #{p}phoenix_kit_sitemap_published (generation_uuid)",
      "COMMENT ON TABLE #{p}phoenix_kit IS '242'",
      "RESET lock_timeout"
    ]
  end

  @doc false
  def down_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_sitemap_published",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_sitemap_files",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_sitemap_blobs",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_sitemap_generations",
      "COMMENT ON TABLE #{p}phoenix_kit IS '241'",
      "RESET lock_timeout"
    ]
  end
end
