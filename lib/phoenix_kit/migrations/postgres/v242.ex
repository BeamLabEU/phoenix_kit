defmodule PhoenixKit.Migrations.Postgres.V242 do
  @moduledoc """
  How an account's email address was proven (`PhoenixKit.Users.Auth.email_proof/1`).

    * **`phoenix_kit_users.email_proof`** (jsonb, nullable): `email` (lowercased), `method`
      and `at` of the latest time the holder of the account proved the address. NULL means
      the address was never proven since this version: there is no backfill, because
      `confirmed_at` does not say who confirmed the account.

  ## Locks

  One nullable column with no default, a catalog-only change. It runs under `lock_timeout`
  and can be run again.

  ## Down

  Drops the column and every proof in it. Accounts have none until their next proven
  sign-in once the column is back.
  """
  use Ecto.Migration

  alias PhoenixKit.Migrations.Postgres.Helpers

  def up(opts) do
    opts |> Map.get(:prefix, "public") |> up_statements() |> Enum.each(&execute/1)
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
      "ALTER TABLE #{p}phoenix_kit_users ADD COLUMN IF NOT EXISTS email_proof jsonb",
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
      "ALTER TABLE #{p}phoenix_kit_users DROP COLUMN IF EXISTS email_proof",
      "COMMENT ON TABLE #{p}phoenix_kit IS '241'",
      "RESET lock_timeout"
    ]
  end
end
