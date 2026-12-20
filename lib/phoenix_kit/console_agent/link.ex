defmodule PhoenixKit.ConsoleAgent.Link do
  @moduledoc """
  One link of this site to a console (V240, `phoenix_kit_console_agent_links`), see
  `PhoenixKit.ConsoleAgent`.

  `private_key` holds the encrypted Ed25519 private key (`enc:v1:` when an encryption key is
  in use); read it only through `PhoenixKit.ConsoleAgent.private_key/1`, never render it.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @type t :: %__MODULE__{}

  @statuses ~w(enrolling awaiting_confirmation active paused)

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  schema "phoenix_kit_console_agent_links" do
    field :console_url, :string
    field :status, :string, default: "enrolling"
    field :console_name, :string
    field :org_name, :string
    field :console_site_id, :string
    field :console_link_id, :string
    field :console_public_key, :string
    field :console_key_id, :string
    field :public_key, :string
    field :key_id, :string
    field :private_key, :string, redact: true
    field :state_hash, :string
    field :state_expires_at, :utc_datetime
    field :linking_user_uuid, UUIDv7
    field :bound_url, :string
    field :chain_current, :string, redact: true
    field :chain_next, :string, redact: true
    field :next_due_at, :utc_datetime
    field :lease_until, :utc_datetime
    field :failures, :integer, default: 0
    field :last_check_in_at, :utc_datetime
    field :last_success_at, :utc_datetime
    field :last_reply_status, :string
    field :last_error, :string
    field :settings, :map, default: %{}
    field :live_lease_until, :utc_datetime
    field :live_owner, :string
    field :live_fence, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  @doc "Console verdicts that suspend sharing until an acknowledged check-in."
  def held_statuses, do: ~w(forked quarantined)

  # A local event (pause or failed request) cannot lift a console hold.
  def local_status(%__MODULE__{last_reply_status: status}, fallback) do
    if status in held_statuses(), do: status, else: fallback
  end

  @doc "The statuses a link can have."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses
end
