defmodule PhoenixKit.Migrations.Postgres.V239 do
  @moduledoc """
  V239: when a session was last used, so a session expires after 60 days without use
  instead of 60 days after sign-in (`PhoenixKit.Users.Auth.SessionValidity`).

  **`phoenix_kit_users_tokens.last_used_at`** (timestamptz, nullable, no default) — moved
  forward, at most about once a day, while the session is used. Every session expiry check
  reads it (`coalesce(last_used_at, inserted_at)`); `inserted_at` keeps meaning "when the
  person authenticated".

  ## Backfill

  Every session row gets `last_used_at = inserted_at`. A session is alive while that value
  is less than 60 days old, so the copy leaves every session exactly as alive or as expired
  as it was: an expired one is never revived. Other token contexts keep NULL; nothing reads
  the column for them. A row left NULL (one written by older code during a rolling deploy)
  is read as its `inserted_at`.

  ## Locks

  One nullable column with no default (a catalog-only change), then one `UPDATE` of the
  session rows. Re-runnable: the backfill touches only rows still NULL.

  ## Down

  Drops the column. Sessions then expire 60 days after sign-in again; one that lives only
  because it was used goes at once.
  """
  use Ecto.Migration

  alias PhoenixKit.Migrations.Postgres.Helpers

  def up(opts) do
    prefix = Map.get(opts, :prefix, "public")
    Helpers.validate_prefix!(prefix)
    Enum.each(up_statements(prefix), &execute/1)
  end

  def down(opts) do
    opts |> Map.get(:prefix, "public") |> down_statements() |> Enum.each(&execute/1)
  end

  @doc false
  def up_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      """
      ALTER TABLE #{p}phoenix_kit_users_tokens
        ADD COLUMN IF NOT EXISTS last_used_at timestamp with time zone
      """,
      """
      UPDATE #{p}phoenix_kit_users_tokens
        SET last_used_at = inserted_at
        WHERE context = 'session' AND last_used_at IS NULL
      """,
      "COMMENT ON TABLE #{p}phoenix_kit IS '239'",
      "RESET lock_timeout"
    ]
  end

  @doc false
  def down_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      "ALTER TABLE #{p}phoenix_kit_users_tokens DROP COLUMN IF EXISTS last_used_at",
      "COMMENT ON TABLE #{p}phoenix_kit IS '238'",
      "RESET lock_timeout"
    ]
  end
end
