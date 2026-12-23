defmodule PhoenixKit.Modules.Sitemap.FileStorage do
  @moduledoc """
  Read access to the published sitemap files, by their old names.

  The sitemap used to be written to the package's own `priv/static`
  directory, which deploys and `mix deps.get` replace. It is now stored in the
  database (`PhoenixKit.Modules.Sitemap.Store`) and served from each server's
  local copy (`PhoenixKit.Modules.Sitemap.LocalStore`). These functions read the
  **published** generation from the database, for tools and the admin page;
  nothing on the request path calls them.

  Names are given without `.xml`, as before: `load_module("sitemap-shop")` is
  the file served at `/sitemaps/sitemap-shop.xml`. Writing goes through a build
  (`PhoenixKit.Modules.Sitemap.Generator.generate_all/1`), never through here.
  """

  alias PhoenixKit.Modules.Sitemap.Store

  @index "sitemap.xml"
  @module_dir "sitemaps/"

  @doc "The published index (`/sitemap.xml`) of the default set."
  @spec load_index() :: {:ok, String.t()} | :error
  def load_index, do: Store.read_published(Store.default_host(), @index)

  @doc "Whether an index is published."
  @spec index_exists?() :: boolean()
  def index_exists?, do: match?({:ok, _}, load_index())

  @doc "The published module file `filename` (without `.xml`)."
  @spec load_module(String.t()) :: {:ok, String.t()} | :error
  def load_module(filename) when is_binary(filename),
    do: Store.read_published(Store.default_host(), @module_dir <> filename <> ".xml")

  @doc "Whether the module file `filename` (without `.xml`) is published."
  @spec module_exists?(String.t()) :: boolean()
  def module_exists?(filename) when is_binary(filename),
    do: filename in list_module_files()

  @doc "The published module files, without `.xml`, sorted."
  @spec list_module_files() :: [String.t()]
  def list_module_files, do: module_names(Store.published_names(Store.default_host()))

  @doc "Hosts that have a published domain-mode set."
  @spec list_domain_hosts() :: [String.t()]
  def list_domain_hosts, do: Enum.reject(Store.published_hosts(), &(&1 == Store.default_host()))

  @doc "The published sitemap names of `host` (without `.xml`): `sitemap`, `sitemap-2`, ..."
  @spec list_domain_filenames(String.t()) :: [String.t()]
  def list_domain_filenames(host) do
    names = Store.published_names(host)
    index = if @index in names, do: ["sitemap"], else: []
    index ++ module_names(names)
  end

  @doc "One published file of a domain-mode host (the name without `.xml`)."
  @spec load_domain_file(String.t(), String.t()) :: {:ok, String.t()} | :error
  def load_domain_file(host, filename \\ "sitemap")
  def load_domain_file(host, "sitemap"), do: Store.read_published(host, @index)

  def load_domain_file(host, filename),
    do: Store.read_published(host, @module_dir <> filename <> ".xml")

  # ── Legacy names ───────────────────────────────────────────────────

  @doc """
  When the published index was published, and its size: `{:ok, mtime, size}`
  with `mtime` an Erlang datetime tuple (UTC), as `File.stat/1` gave it.
  """
  @spec get_file_stat() :: {:ok, tuple(), non_neg_integer()} | :error
  def get_file_stat, do: stat(@index)

  @doc "As `get_file_stat/0`, for one module file (the name without `.xml`)."
  @spec get_module_stat(String.t()) :: {:ok, tuple(), non_neg_integer()} | :error
  def get_module_stat(filename) when is_binary(filename),
    do: stat(@module_dir <> filename <> ".xml")

  defp stat(name) do
    case Store.published_file_stat(Store.default_host(), name) do
      {:ok, at, size} -> {:ok, NaiveDateTime.to_erl(at), size}
      :error -> :error
    end
  end

  @doc "Same as `load_index/0`."
  @spec load() :: {:ok, String.t()} | :error
  def load, do: load_index()

  @doc "Same as `index_exists?/0`."
  @spec exists?() :: boolean()
  def exists?, do: index_exists?()

  @doc false
  @spec load(String.t()) :: {:ok, String.t()} | :error
  def load(_style), do: load()

  @doc false
  @spec exists?(String.t()) :: boolean()
  def exists?(_style), do: exists?()

  defp module_names(names) do
    for @module_dir <> rest <- names, String.ends_with?(rest, ".xml") do
      String.trim_trailing(rest, ".xml")
    end
    |> Enum.sort()
  end
end
