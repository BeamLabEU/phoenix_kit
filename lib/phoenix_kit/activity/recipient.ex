defmodule PhoenixKit.Activity.Recipient do
  @moduledoc """
  A recipient of a fanned-out activity entry who gets it in a digest (V243).

  `PhoenixKit.Notifications.fan_out_from_activity/2` writes one row per entry,
  user and channel (`"inapp"` or a channel key) when the user's cadence for the
  entry's type on that channel is a digest; `PhoenixKit.Notifications.DigestWorker`
  counts the rows beside the entries whose `target_uuid` is the user. Never for
  the entry's own stored target (the digest counts that one already) and never
  for an immediate channel (delivered at once). `inserted_at` is the time
  the row is written, so a late fan-out falls in the next digest window.

  Rows go with their entry and their user (`ON DELETE CASCADE`); nothing else
  deletes them.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "phoenix_kit_activity_recipients" do
    field(:activity_uuid, UUIDv7)
    field(:user_uuid, UUIDv7)
    field(:channel, :string)
    field(:inserted_at, :utc_datetime)
  end
end
