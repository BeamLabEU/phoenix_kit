defmodule PhoenixKit.Modules.Sitemap.Store.Generation do
  @moduledoc """
  One sitemap build (`phoenix_kit_sitemap_generations`).

  `status` is `"building"` while the job writes it, `"published"` once a host's
  pointer names it, `"superseded"` when a newer one replaced it (kept for a while,
  so a crawler holding the old index still finds its files) and `"failed"` when it
  was not published; `error` says why. The v7 uuid orders the builds.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "phoenix_kit_sitemap_generations" do
    field :status, :string, default: "building"
    field :url_count, :integer, default: 0
    field :file_count, :integer, default: 0
    field :error, :string
    field :metadata, :map, default: %{}
    field :started_at, :naive_datetime
    field :finished_at, :naive_datetime
    field :published_at, :naive_datetime
    field :superseded_at, :naive_datetime
  end
end
