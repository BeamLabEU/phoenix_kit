defmodule PhoenixKit.Migrations.Postgres.V243 do
  @moduledoc """
  The recipients of a fanned-out activity entry who get it in a digest
  (`PhoenixKit.Notifications.fan_out_from_activity/2`).

    * **`phoenix_kit_activity_recipients`** (new): one row per entry, user and
      channel (`"inapp"` or a channel key) for a fanned-out recipient whose cadence
      for that channel is a digest. `DigestWorker` counts these rows beside the
      entries whose `target_uuid` is the user. `inserted_at` is the time the row
      is written, so a recipient fanned out after a digest has already read the
      entry's window is counted in the next one.
      `ON DELETE CASCADE` from the activity entry and from the user: a row lives
      and goes with its entry. Nothing else deletes it.

  ## Locks

  One new table; nothing existing is touched. Every statement can be run again.

  ## Down

  Drops the table. Older code delivers a fanned-out recipient's digest cadence
  immediately instead.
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
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_activity_recipients (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        activity_uuid uuid NOT NULL,
        user_uuid uuid NOT NULL,
        channel varchar(100) NOT NULL,
        inserted_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        CONSTRAINT phoenix_kit_activity_recipients_activity_uuid_fkey
          FOREIGN KEY (activity_uuid)
          REFERENCES #{p}phoenix_kit_activities(uuid) ON DELETE CASCADE,
        CONSTRAINT phoenix_kit_activity_recipients_user_uuid_fkey
          FOREIGN KEY (user_uuid)
          REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE CASCADE
      )
      """,
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_activity_recipients_unique_index ON #{p}phoenix_kit_activity_recipients (activity_uuid, user_uuid, channel)",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_activity_recipients_user_channel_index ON #{p}phoenix_kit_activity_recipients (user_uuid, channel, inserted_at)",
      "COMMENT ON TABLE #{p}phoenix_kit IS '243'",
      "RESET lock_timeout"
    ]
  end

  @doc false
  def down_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_activity_recipients",
      "COMMENT ON TABLE #{p}phoenix_kit IS '242'",
      "RESET lock_timeout"
    ]
  end
end
