defmodule PhoenixKit.Modules.Sitemap.Store.Blob do
  @moduledoc """
  The gzipped bytes of one distinct sitemap file (`phoenix_kit_sitemap_blobs`), keyed
  by `content_hash`, the sha256 of the uncompressed bytes. A file that is the same in
  two generations is stored once. `touched_at` moves whenever a build uses the blob, so
  the clean-up never removes one a running build has just named.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "phoenix_kit_sitemap_blobs" do
    field :content_hash, :string
    field :body, :binary
    field :byte_size, :integer
    field :inserted_at, :naive_datetime
    field :touched_at, :naive_datetime
  end
end
