defmodule PhoenixKit.Users.RelationshipType do
  @moduledoc """
  One kind of link between accounts, defined by the app or an admin as data.

    * `key` — the stable machine value (`manager`). Lowercase letters, digits and
      `_`, starting with a letter. Never translated. Made from the name unless given.
    * `from_kind` / `to_kind` — `person` or `organization` on each end.
    * `can_act` — the from-person may enter the to-company through the switcher.
      A link of this type lives in `phoenix_kit_organization_managers`, and every
      row of that table means "may act", so the session code needs no type filter.
      A type with it off grants nothing: its links live in
      `phoenix_kit_account_links` (`PhoenixKit.Users.AccountLinks`), which no access
      decision reads.
    * `can_manage` — they may also manage the company's people and profile.
    * `mutual` — both ends call the link the same ("Partner"), so it has one name
      and no direction. Only for a type that does not act and joins two accounts
      of one kind.
    * `data` — core's multilang JSONB (`PhoenixKit.Utils.Multilang`): the translated
      `_name` and `_inverse_name`. For an acting type they are the singular and the
      name for several people ("Manager", "Managers"). For a two-sided type between
      organizations they are how each end reads it, before the other end's name
      ("Client of", "Supplier of"). The built-in types are seeded with an empty
      `data`, so their names are gettext strings until an admin overrides them.
    * `status` — `active` or `archived`. Archiving stops new links; existing links
      and their sessions carry on.
    * `builtin` — seeded by the migration, never castable. It cannot be deleted.
      `manager`, the default of every grant, cannot be archived either; a site with no
      use for `staff` archives it.

  ⚠️ `key`, the two kinds, `can_act`, `can_manage` and `mutual` are **fixed at
  creation**: `update_changeset/2` does not cast them. `can_act` decides which table a
  link lives in, turning off `can_manage` would leave companies without a manager, past
  the last-manager rule, with nobody asked, and `mutual` decides how a link's two ends
  are stored. To change one, make a new type and move the links.

  Two shapes exist for now: a person acting for an organization (`can_act`), and a link
  between two organizations that grants nothing. `create_changeset/2` refuses the rest
  (a person linked without acting, person to person) until someone needs them; the
  links table already holds any pair of kinds.
  """

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKit.Utils.Multilang

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  # The built-in `manager` type, seeded by V229 and named by the column default of
  # `phoenix_kit_organization_managers.relationship_type_uuid`.
  @manager_uuid "019a0000-0000-7000-8000-000000000229"
  @manager_key "manager"

  @statuses ~w(active archived)
  @kinds ~w(person organization)
  @key_format ~r/\A[a-z][a-z0-9_]*\z/
  @key_max 64

  @fixed ~w(key from_kind to_kind can_act can_manage mutual)a
  @editable ~w(data status position)a
  @virtual ~w(name inverse_name)a

  @type t :: %__MODULE__{
          uuid: UUIDv7.t() | nil,
          key: String.t() | nil,
          data: map(),
          from_kind: String.t() | nil,
          to_kind: String.t() | nil,
          can_act: boolean(),
          can_manage: boolean(),
          mutual: boolean(),
          status: String.t(),
          position: integer(),
          builtin: boolean(),
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "phoenix_kit_relationship_types" do
    field :key, :string
    field :data, :map, default: %{}
    field :from_kind, :string
    field :to_kind, :string
    field :can_act, :boolean, default: false
    field :can_manage, :boolean, default: false
    field :mutual, :boolean, default: false
    field :status, :string, default: "active"
    field :position, :integer, default: 0
    field :builtin, :boolean, default: false

    # The primary-language names, for the form's primary tab. Never persisted:
    # `sync_data/1` folds a change into `data`.
    field :name, :string, virtual: true
    field :inverse_name, :string, virtual: true

    timestamps(type: :utc_datetime)
  end

  @doc "The uuid of the built-in `manager` type."
  @spec manager_uuid() :: String.t()
  def manager_uuid, do: @manager_uuid

  @doc "The longest key."
  @spec key_max() :: pos_integer()
  def key_max, do: @key_max

  @doc "The fields fixed at creation, for comparing what a host asks of `ensure/3`."
  @spec fixed_fields() :: [atom()]
  def fixed_fields, do: @fixed

  @doc "Changeset for a new type. `builtin` is never castable."
  @spec create_changeset(t(), map()) :: Ecto.Changeset.t(t())
  def create_changeset(%__MODULE__{} = type, attrs) do
    type
    |> cast(attrs, @fixed ++ @editable ++ @virtual)
    |> validate_data_shape()
    |> sync_data()
    |> derive_key()
    |> validate_required(@fixed)
    |> validate_key()
    |> validate_inclusion(:from_kind, @kinds)
    |> validate_inclusion(:to_kind, @kinds)
    |> validate_shape()
    |> validate_editable()
    |> validate_primary_name()
    |> validate_inverse_name()
    |> unique_constraint(:key,
      name: :phoenix_kit_relationship_types_key_index,
      message: "is already taken"
    )
    |> check_constraint(:can_manage, name: :phoenix_kit_relationship_types_manage_check)
    |> check_constraint(:can_act, name: :phoenix_kit_relationship_types_act_check)
    |> check_constraint(:mutual, name: :phoenix_kit_relationship_types_mutual_check)
  end

  @doc """
  Changeset for edits: names, position and status only. `manager` cannot be archived.
  """
  @spec update_changeset(t(), map()) :: Ecto.Changeset.t(t())
  def update_changeset(%__MODULE__{} = type, attrs) do
    type
    |> cast(attrs, @editable ++ @virtual)
    |> validate_data_shape()
    |> sync_data()
    |> validate_editable()
    |> validate_builtin_stays_active()
    |> validate_primary_name()
    |> validate_inverse_name()
  end

  # The form edits the primary-language names as plain fields and, with translations
  # on, ships the merged `data` alongside them. When only the plain fields arrive
  # they fold into `data` under the primary language. When `data` is supplied it is
  # the truth: the form already merged it.
  defp sync_data(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  defp sync_data(changeset) do
    fields =
      for {field, key} <- [name: "_name", inverse_name: "_inverse_name"],
          Map.has_key?(changeset.params, Atom.to_string(field)),
          into: %{},
          do: {key, get_field(changeset, field) || ""}

    if Map.has_key?(changeset.params, "data") or fields == %{} do
      changeset
    else
      existing = get_field(changeset, :data) || %{}
      primary = existing["_primary_language"] || Multilang.primary_language()
      merged = Map.merge(Multilang.get_primary_data(existing), fields)
      put_change(changeset, :data, Multilang.put_language_data(existing, primary, merged))
    end
  end

  # The key comes from the primary-language name unless one was given.
  defp derive_key(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  defp derive_key(changeset) do
    with key when key in [nil, ""] <- get_field(changeset, :key),
         name when is_binary(name) <- Multilang.text_field(get_field(changeset, :data), "name"),
         derived when derived != "" <- key_from(name) do
      put_change(changeset, :key, derived)
    else
      _ -> changeset
    end
  end

  @doc """
  A machine key from a name: ASCII letters and digits, lowercased, `_` between words,
  starting with a letter. `""` when nothing usable is left (a Cyrillic-only name), and
  the form then asks for a key.
  """
  @spec key_from(String.t()) :: String.t()
  def key_from(name) when is_binary(name) do
    name
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
    |> String.replace(~r/\A[0-9_]+/, "")
    |> String.slice(0, @key_max)
    |> String.trim_trailing("_")
  end

  defp validate_key(changeset) do
    changeset
    |> validate_length(:key, min: 1, max: @key_max)
    |> validate_format(:key, @key_format,
      message: "must be lowercase letters, digits and _, starting with a letter"
    )
  end

  # The two shapes a type can have: a person acting for an organization, or two
  # organizations linked with no access.
  defp validate_shape(changeset) do
    kinds = {get_field(changeset, :from_kind), get_field(changeset, :to_kind)}

    case {get_field(changeset, :can_act), kinds} do
      {true, {"person", "organization"}} ->
        if get_field(changeset, :mutual),
          do: add_error(changeset, :mutual, "is not available for a type that acts"),
          else: changeset

      {true, _kinds} ->
        add_error(changeset, :can_act, "needs a person acting for an organization")

      {_no, {"organization", "organization"}} ->
        if get_field(changeset, :can_manage),
          do: add_error(changeset, :can_manage, "needs a type that acts"),
          else: changeset

      {_no, _kinds} ->
        add_error(changeset, :can_act, "only links between organizations are available")
    end
  end

  defp validate_editable(changeset) do
    changeset
    |> validate_required(@editable)
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:position, greater_than_or_equal_to: 0)
  end

  defp validate_builtin_stays_active(changeset) do
    if changeset.data.key == @manager_key and get_field(changeset, :status) != "active",
      do: add_error(changeset, :status, "this type cannot be archived"),
      else: changeset
  end

  # `data` is the one castable free-form field, and a string or list there would
  # crash every reader.
  defp validate_data_shape(changeset) do
    if Multilang.valid_text_data?(get_field(changeset, :data)),
      do: changeset,
      else: add_error(changeset, :data, "is invalid")
  end

  # A built-in falls back to its gettext name; every other type needs one.
  defp validate_primary_name(%{data: %{builtin: true}} = changeset), do: changeset

  defp validate_primary_name(changeset) do
    if Multilang.text_field(get_field(changeset, :data), "name"),
      do: changeset,
      else: add_error(changeset, :name, "can't be blank")
  end

  # A two-sided type that does not act is read from both ends ("Client of" on one
  # organization's page, "Supplier of" on the other's), so the other end needs its
  # name too. An acting type's second name is the plural, and optional.
  defp validate_inverse_name(changeset) do
    two_sided? = not get_field(changeset, :can_act) and not get_field(changeset, :mutual)

    if two_sided? and is_nil(Multilang.text_field(get_field(changeset, :data), "inverse_name")),
      do: add_error(changeset, :inverse_name, "can't be blank"),
      else: changeset
  end

  @doc """
  Whether the type links two organizations. Such a link grants no access and lives in
  `phoenix_kit_account_links`.
  """
  @spec between_organizations?(t()) :: boolean()
  def between_organizations?(%__MODULE__{can_act: false, from_kind: kind, to_kind: kind}),
    do: kind == "organization"

  def between_organizations?(%__MODULE__{}), do: false
end
