defmodule PhoenixKit.Migrations.Postgres.V240 do
  @moduledoc """
  V240: the site's links to PhoenixKit Console (`PhoenixKit.ConsoleAgent`).

  **`phoenix_kit_console_agent_links`**: one row per console this site is linked to (or is
  linking to). The settings page creates one, but nothing limits the table to one row: a
  site may later report to more than one console (an agency's and phoenixkit.eu's).

    * the console: `console_url` (its origin), `console_name`, `org_name`, the ids it gave
      this site (`console_site_id`, `console_link_id`, unique where set) and its public key
      (`console_public_key`, base64url, with `console_key_id`)
    * this site's own key pair: `public_key` / `key_id` and `private_key`, stored encrypted
      (`PhoenixKit.Integrations.Encryption`, rotated by `KeyRotation`)
    * linking: `state_hash` (SHA-256 of the single-use state sent to the console),
      `state_expires_at`, `linking_user_uuid` (the admin who started it; the callback must
      come back to them; SET NULL on delete)
    * `bound_url`: the site's public origin when it was linked, what check-ins report
    * the chain token: `chain_current` (the last token the console acknowledged) and
      `chain_next` (the successor committed before it is sent, so a lost reply is resent
      unchanged)
    * scheduling: `next_due_at`, `lease_until` (the one check-in running), `failures`
    * what happened last: `last_check_in_at`, `last_success_at`, `last_reply_status`,
      `last_error`
    * `settings` (jsonb): what this site shares with this console, per item; live view
      options
    * live view: `live_lease_until`, `live_owner`, `live_fence` (which node of the site holds
      the one live socket to the console, and the fencing token it connected with)

  `status`: `enrolling` → `awaiting_confirmation` → `active`; `paused` (revoked by the
  console, or stopped by an admin) keeps the key: the site never deletes it on its own.

  ## Locks

  A new table and its indexes. Re-runnable.

  ## Down

  Drops the table.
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
    id = Helpers.uuid_v7_call(prefix)

    [
      "SET lock_timeout = '5000ms'",
      """
      CREATE TABLE IF NOT EXISTS #{p}phoenix_kit_console_agent_links (
        uuid uuid PRIMARY KEY DEFAULT #{id},
        console_url text NOT NULL,
        status varchar(32) NOT NULL DEFAULT 'enrolling',
        console_name text,
        org_name text,
        console_site_id varchar(64),
        console_link_id varchar(64),
        console_public_key text,
        console_key_id varchar(32),
        public_key text NOT NULL,
        key_id varchar(32) NOT NULL,
        private_key text NOT NULL,
        state_hash varchar(64),
        state_expires_at timestamp(0) without time zone,
        linking_user_uuid uuid REFERENCES #{p}phoenix_kit_users(uuid) ON DELETE SET NULL,
        bound_url text NOT NULL,
        chain_current text,
        chain_next text,
        next_due_at timestamp(0) without time zone,
        lease_until timestamp(0) without time zone,
        failures integer NOT NULL DEFAULT 0,
        last_check_in_at timestamp(0) without time zone,
        last_success_at timestamp(0) without time zone,
        last_reply_status varchar(32),
        last_error text,
        settings jsonb NOT NULL DEFAULT '{}'::jsonb,
        live_lease_until timestamp(0) without time zone,
        live_owner varchar(160),
        live_fence bigint NOT NULL DEFAULT 0,
        inserted_at timestamp(0) without time zone NOT NULL DEFAULT now(),
        updated_at timestamp(0) without time zone NOT NULL DEFAULT now()
      )
      """,
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_console_agent_links_console_link_id_index ON #{p}phoenix_kit_console_agent_links (console_link_id) WHERE console_link_id IS NOT NULL",
      "CREATE UNIQUE INDEX IF NOT EXISTS phoenix_kit_console_agent_links_state_hash_index ON #{p}phoenix_kit_console_agent_links (state_hash) WHERE state_hash IS NOT NULL",
      "CREATE INDEX IF NOT EXISTS phoenix_kit_console_agent_links_status_index ON #{p}phoenix_kit_console_agent_links (status)",
      "COMMENT ON TABLE #{p}phoenix_kit IS '240'",
      "RESET lock_timeout"
    ]
  end

  @doc false
  def down_statements(prefix) do
    Helpers.validate_prefix!(prefix)
    p = prefix <> "."

    [
      "SET lock_timeout = '5000ms'",
      "DROP TABLE IF EXISTS #{p}phoenix_kit_console_agent_links",
      "COMMENT ON TABLE #{p}phoenix_kit IS '240'",
      "RESET lock_timeout"
    ]
  end
end
