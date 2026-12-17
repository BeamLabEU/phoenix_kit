defmodule PhoenixKit.Migrations.Postgres.V241 do
  @moduledoc """
  Links between accounts that grant no access (`PhoenixKit.Users.AccountLinks`).

  Plan: `dev_docs/plans/2026-11-07-account-relationships.md`, Phase 2.

    * **`phoenix_kit_account_links`** (new): one row per link between two accounts, of a
      relationship type that has `can_act` off. `from_uuid` and `to_uuid` (`ON DELETE
      CASCADE`: a deleted account takes its links with it), `relationship_type_uuid` (`ON
      DELETE RESTRICT`, so a type with a link, an ended one included, counts as in use),
      `created_by_uuid`, and `ended_at` / `ended_by_uuid`, set when the link ends. Ending
      keeps the row and adding the link again makes a new one, so a pair's history stays.
      The partial unique index allows one live link per pair, type and direction.
    * **`phoenix_kit_relationship_types`** gains `mutual`: a type both ends call the same
      ("Partner"). The check allows it only on a type that does not act and joins two
      accounts of one kind. A mutual link is stored with the smaller uuid as `from_uuid`,
      so the same unique index also refuses its mirror.

  No access decision reads the new table: the session and permission code read
  `phoenix_kit_organization_managers` only.

  ## Locks

  A new table, one additive column with a constant default (catalog-only) and one check
  on a small table. Everything runs under `lock_timeout`, and every statement can be run
  again.

  ## Down

  Drops the table, with every link and its history, and deletes the relationship types
  that do not act: code older than this version offers every type for a person's link and
  would refuse them one by one.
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
      "ALTER TABLE #{p}phoenix_kit_relationship_types ADD COLUMN IF NOT EXISTS mutual boolean NOT NULL DEFAULT false",
      constraint(
        prefix,
        "phoenix_kit_relationship_types",
        "phoenix_kit_relationship_types_mutual_check",
        "CHECK (NOT mutual OR (NOT can_act AND from_kind = to_kind))"
      ),
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_account_links (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        from_uuid uuid NOT NULL,
        to_uuid uuid NOT NULL,
        relationship_type_uuid uuid NOT NULL,
        created_by_uuid uuid,
        ended_at timestamp(0) without time zone,
        ended_by_uuid uuid,
        metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
        inserted_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        updated_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        CONSTRAINT phoenix_kit_account_links_not_self_check CHECK (from_uuid <> to_uuid),
        CONSTRAINT pk_account_links_from_fkey
          FOREIGN KEY (from_uuid) REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE CASCADE,
        CONSTRAINT pk_account_links_to_fkey
          FOREIGN KEY (to_uuid) REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE CASCADE,
        CONSTRAINT pk_account_links_relationship_type_fkey
          FOREIGN KEY (relationship_type_uuid)
          REFERENCES #{p}phoenix_kit_relationship_types(uuid) ON DELETE RESTRICT,
        CONSTRAINT pk_account_links_created_by_fkey
          FOREIGN KEY (created_by_uuid) REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE SET NULL,
        CONSTRAINT pk_account_links_ended_by_fkey
          FOREIGN KEY (ended_by_uuid) REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE SET NULL
      )
      """,
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_account_links_live_index ON #{p}phoenix_kit_account_links (from_uuid, to_uuid, relationship_type_uuid) WHERE ended_at IS NULL",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_account_links_from_index ON #{p}phoenix_kit_account_links (from_uuid)",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_account_links_to_index ON #{p}phoenix_kit_account_links (to_uuid)",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_account_links_type_index ON #{p}phoenix_kit_account_links (relationship_type_uuid)",
      "COMMENT ON TABLE #{p}phoenix_kit IS '241'",
      "RESET lock_timeout"
    ]
  end

  @doc false
  def down_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_account_links",
      "DELETE FROM #{p}phoenix_kit_relationship_types WHERE NOT can_act",
      "ALTER TABLE #{p}phoenix_kit_relationship_types DROP CONSTRAINT IF EXISTS phoenix_kit_relationship_types_mutual_check",
      "ALTER TABLE #{p}phoenix_kit_relationship_types DROP COLUMN IF EXISTS mutual",
      "COMMENT ON TABLE #{p}phoenix_kit IS '240'",
      "RESET lock_timeout"
    ]
  end

  defp constraint(prefix, table, name, definition) do
    """
    DO $$ BEGIN
      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        WHERE c.conname = '#{name}' AND t.relname = '#{table}' AND n.nspname = '#{prefix}'
      ) THEN
        ALTER TABLE #{prefix}.#{table} ADD CONSTRAINT #{name} #{definition};
      END IF;
    END $$
    """
  end
end
