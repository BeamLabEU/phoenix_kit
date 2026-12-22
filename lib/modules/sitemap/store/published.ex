defmodule PhoenixKit.Modules.Sitemap.Store.Published do
  @moduledoc """
  The published generation of one host (`phoenix_kit_sitemap_published`). Servers
  read this pointer, never the newest generation, which may still be unfinished.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "phoenix_kit_sitemap_published" do
    field :host, :string
    field :generation_uuid, UUIDv7
    field :published_at, :naive_datetime
  end
end
