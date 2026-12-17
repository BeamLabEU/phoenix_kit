defmodule PhoenixKit.Users.AccountLink do
  @moduledoc """
  A link between two accounts that grants no access: "A is a client of B".

  Its type is a `PhoenixKit.Users.RelationshipType` with `can_act` off. `from` and `to`
  are the two ends as the type names them; a mutual type has no direction, and its link
  is stored with the smaller uuid as `from`, so one unique index refuses both a second
  link and its mirror.

  An ended link keeps its row (`ended_at`, `ended_by`), and the same link made again is a
  new row. Rows are written only by `PhoenixKit.Users.AccountLinks`, which checks who
  asks and what the two accounts are.

  ⚠️ No access decision reads this table. A link that lets a person act for an
  organization is a `PhoenixKit.Users.OrganizationManager`.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.RelationshipType

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  schema "phoenix_kit_account_links" do
    belongs_to :from, User, foreign_key: :from_uuid, references: :uuid
    belongs_to :to, User, foreign_key: :to_uuid, references: :uuid

    belongs_to :relationship_type, RelationshipType,
      foreign_key: :relationship_type_uuid,
      references: :uuid

    belongs_to :created_by, User, foreign_key: :created_by_uuid, references: :uuid
    belongs_to :ended_by, User, foreign_key: :ended_by_uuid, references: :uuid

    field :ended_at, :utc_datetime
    field :metadata, :map, default: %{}

    timestamps(type: :utc_datetime)
  end

  @doc "A new link. The context has checked the accounts, the type and who asks."
  def changeset(link, attrs) do
    link
    |> cast(attrs, [:from_uuid, :to_uuid, :relationship_type_uuid, :created_by_uuid, :metadata])
    |> validate_required([:from_uuid, :to_uuid, :relationship_type_uuid, :metadata])
    |> foreign_key_constraint(:from_uuid, name: :pk_account_links_from_fkey)
    |> foreign_key_constraint(:to_uuid, name: :pk_account_links_to_fkey)
    |> foreign_key_constraint(:relationship_type_uuid,
      name: :pk_account_links_relationship_type_fkey
    )
    |> foreign_key_constraint(:created_by_uuid, name: :pk_account_links_created_by_fkey)
    |> check_constraint(:to_uuid, name: :phoenix_kit_account_links_not_self_check)
    |> unique_constraint([:from_uuid, :to_uuid, :relationship_type_uuid],
      name: :phoenix_kit_account_links_live_index
    )
  end
end
