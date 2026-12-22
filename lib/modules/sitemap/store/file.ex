defmodule PhoenixKit.Modules.Sitemap.Store.File do
  @moduledoc """
  One file of a generation (`phoenix_kit_sitemap_files`): its host (`""` for the
  default set, otherwise a domain-mode host), its name as served (`sitemap.xml`,
  `sitemaps/sitemap-shop.xml`, `sitemap-grouped.html`) and the blob holding its bytes.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "phoenix_kit_sitemap_files" do
    field :generation_uuid, UUIDv7
    field :host, :string, default: ""
    field :name, :string
    field :content_hash, :string
    field :byte_size, :integer
    field :url_count, :integer, default: 0
    field :inserted_at, :naive_datetime
  end
end
