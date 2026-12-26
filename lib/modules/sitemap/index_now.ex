defmodule PhoenixKit.Modules.Sitemap.IndexNow do
  @moduledoc """
  Tells the IndexNow search engines (Bing, Yandex, Seznam, Naver, ...) which URLs
  changed, right after a new sitemap generation is published.

  Off by default (`sitemap_indexnow_enabled`, a switch on Settings -> Sitemap).
  Switching it on creates the key (`sitemap_indexnow_key`) once; the key file is then
  served at `/indexnow-<key>.txt` (`key_path/1`), and each published generation queues
  `PhoenixKit.Modules.Sitemap.IndexNowWorker`, which submits the URLs that changed since
  the previous published generation (`submissions/3`).

  ## Configuration

      config :phoenix_kit, sitemap: [indexnow_endpoint: "https://www.bing.com/indexnow"]

  The default endpoint is `https://api.indexnow.org/indexnow`, which shares every
  submission with all the IndexNow engines.

  Plan: `dev_docs/plans/2026-12-23-sitemap-indexnow.md`.
  """

  require Logger

  alias PhoenixKit.Modules.Crawlers
  alias PhoenixKit.Modules.Sitemap
  alias PhoenixKit.Modules.Sitemap.IndexNowWorker
  alias PhoenixKit.Modules.Sitemap.LocalStore
  alias PhoenixKit.Modules.Sitemap.RouteResolver
  alias PhoenixKit.Modules.Sitemap.Store
  alias PhoenixKit.PubSub.Manager, as: PubSubManager
  alias PhoenixKit.Settings
  alias PhoenixKit.Settings.Queries, as: SettingsQueries
  alias PhoenixKit.WebsiteAccess.Gate

  @enabled_key "sitemap_indexnow_enabled"
  @key_key "sitemap_indexnow_key"
  @last_submission_key "sitemap_indexnow_last_submission"
  @default_endpoint "https://api.indexnow.org/indexnow"
  @key_file_prefix "indexnow-"
  # The protocol's limit for one request, and how many requests one generation may
  # send per host (a first submission of a very large site is cut there).
  @max_urls 10_000
  @max_requests_per_host 10

  @url_block ~r{<url>(.*?)</url>}s
  @loc ~r{<loc>(.*?)</loc>}s
  @lastmod ~r{<lastmod>(.*?)</lastmod>}s

  @type submission :: %{
          host: String.t(),
          key_location: String.t(),
          urls: [String.t()],
          truncated: boolean()
        }

  # ── Settings ────────────────────────────────────────────────────────

  @doc "The settings switch alone (the Sitemap module may still be off)."
  @spec switched_on?() :: boolean()
  def switched_on?, do: Settings.get_boolean_setting(@enabled_key, false)

  @doc "True when the key file is served: module, switch and key."
  @spec enabled?() :: boolean()
  def enabled?, do: Sitemap.enabled?() and switched_on?() and key() != nil

  @doc """
  True when submissions are sent: `enabled?/0`, the site is not set to noindex
  (Crawlers), and the website password gate is off. A noindex site asks engines to
  stay away, so nothing is pushed to them, even when its sitemap is exempt from
  noindex; a gated site serves its pages to nobody an engine would send.
  """
  @spec submitting?() :: boolean()
  def submitting?, do: enabled?() and not no_index?() and not gated?()

  defp gated?, do: Gate.enabled?()

  @doc """
  The key, read from the database rather than this server's settings cache, when
  submissions are on; else `nil`. For the job: on a cluster another server's cache may
  not have seen the switch or a new key yet (up to its five-minute TTL).

  Raises when the database cannot answer. `Settings.get_setting/1` says "unset" then,
  which read as "off": the job was cancelled and that generation's changes were never
  submitted. A raise fails the attempt, and the job is tried again.
  """
  @spec current_key() :: String.t() | nil
  def current_key do
    with "true" <- read_setting!("sitemap_enabled"),
         "true" <- read_setting!(@enabled_key),
         key when is_binary(key) and key != "" <- read_setting!(@key_key),
         false <- no_index?(),
         false <- gated?() do
      key
    else
      _ -> nil
    end
  end

  defp read_setting!(key) do
    case SettingsQueries.get_setting_by_key(key) do
      %{value: value} -> value
      nil -> nil
    end
  end

  defp no_index? do
    Crawlers.no_index_enabled?()
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @doc "The key, or `nil` before the switch was first turned on."
  @spec key() :: String.t() | nil
  def key do
    case Settings.get_setting_cached(@key_key, nil) do
      key when is_binary(key) and key != "" -> key
      _ -> nil
    end
  end

  @doc """
  Turns submissions on: creates the key the first time (kept when switched off, so the
  engines' verification of it stays valid) and queues one submission of the published
  sitemap. `opts` go to the settings writes (`:actor_uuid`, `:source`).
  """
  @spec enable(keyword()) :: {:ok, String.t()} | {:error, term()}
  def enable(opts \\ []) do
    key = key() || new_key()
    already_on? = switched_on?()

    with {:ok, _} <- ensure_key(key, opts),
         {:ok, _} <- Settings.update_boolean_setting(@enabled_key, true, opts) do
      unless already_on?, do: enqueue_published(:all, key)
      {:ok, key}
    end
  end

  @doc """
  Replaces the key: the old key file answers 404 at once, the new one is served, and
  the published sitemap is submitted again under the new key. For a key that was
  misused (anyone who can read the key file can submit this site's URLs with it).
  """
  @spec rotate_key(keyword()) :: {:ok, String.t()} | {:error, term()}
  def rotate_key(opts \\ []) do
    key = new_key()

    with {:ok, _} <- Settings.update_setting(@key_key, key, opts) do
      if switched_on?(), do: enqueue_published(:all, key)
      {:ok, key}
    end
  end

  @doc "Turns submissions off. The key stays, and the key file answers 404."
  @spec disable(keyword()) :: {:ok, term()} | {:error, term()}
  def disable(opts \\ []), do: Settings.update_boolean_setting(@enabled_key, false, opts)

  defp ensure_key(key, opts) do
    if Settings.get_setting(@key_key, nil) == key,
      do: {:ok, key},
      else: Settings.update_setting(@key_key, key, opts)
  end

  # 32 lowercase hex characters (the protocol allows 8-128 of a-z, A-Z, 0-9 and "-").
  defp new_key, do: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

  @doc "The path of the key file at the site root: `/indexnow-<key>.txt`."
  @spec key_path(String.t()) :: String.t()
  def key_path(key), do: "/" <> key_file_name(key)

  @doc "The key file's name: `indexnow-<key>.txt`."
  @spec key_file_name(String.t()) :: String.t()
  def key_file_name(key), do: @key_file_prefix <> key <> ".txt"

  @doc """
  The key, when `name` (the segment after `/indexnow-`) names the current key file and
  submissions are on; else `:error`. The module switch is this server's snapshot
  (`LocalStore.enabled?/0`, what the sitemap files answer by), the key and the
  IndexNow switch two settings-cache reads.
  """
  @spec key_file(String.t()) :: {:ok, String.t()} | :error
  def key_file(name) when is_binary(name) do
    with true <- LocalStore.enabled?(),
         key when is_binary(key) <- key(),
         true <- name == key <> ".txt",
         true <- switched_on?() do
      {:ok, key}
    else
      _ -> :error
    end
  end

  def key_file(_), do: :error

  @doc "Where submissions go (`config :phoenix_kit, sitemap: [indexnow_endpoint: ...]`)."
  @spec endpoint() :: String.t()
  def endpoint do
    Keyword.get(Application.get_env(:phoenix_kit, :sitemap, []), :indexnow_endpoint) ||
      @default_endpoint
  end

  @doc "The protocol's per-request limit."
  @spec max_urls() :: pos_integer()
  def max_urls, do: @max_urls

  @doc "The most URLs one generation sends per host (`max_urls/0` per request)."
  @spec max_urls_per_host() :: pos_integer()
  def max_urls_per_host, do: @max_urls * @max_requests_per_host

  # ── Queueing ────────────────────────────────────────────────────────

  @doc """
  Queues the submission for a generation that was just published, when submissions are
  on. Never raises and never fails the publish: an error is logged.
  """
  @spec after_publish(Ecto.UUID.t()) :: :ok
  def after_publish(generation) do
    if submitting?(), do: enqueue(generation, :changed, key())
    :ok
  rescue
    error ->
      Logger.warning("Sitemap: IndexNow submission not queued: #{Exception.message(error)}")
      :ok
  catch
    :exit, reason ->
      Logger.warning("Sitemap: IndexNow submission not queued: #{inspect(reason)}")
      :ok
  end

  defp enqueue_published(mode, key) do
    case Store.published_generation() do
      %{uuid: generation} -> enqueue(generation, mode, key)
      nil -> :ok
    end
  rescue
    error ->
      Logger.warning("Sitemap: IndexNow submission not queued: #{Exception.message(error)}")
      :ok
  catch
    :exit, reason ->
      Logger.warning("Sitemap: IndexNow submission not queued: #{inspect(reason)}")
      :ok
  end

  # The key is part of the job: a job queued under a key that was replaced since is
  # cancelled, and the one queued by the replacement is not taken for its duplicate.
  defp enqueue(generation, mode, key) do
    %{"generation" => generation, "mode" => to_string(mode), "key" => key}
    |> IndexNowWorker.new()
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("Sitemap: IndexNow submission not queued: #{inspect(reason)}")
        :ok
    end
  end

  # ── What to submit ──────────────────────────────────────────────────

  @doc """
  The requests to send for `generation`: per host, chunks of `max_urls/0`.

  `:changed` compares the generation with the previous published one. Only files
  whose content hash changed (or that appeared or disappeared) are read; from them it
  sends the URLs that are new or carry a new `lastmod`, then the URLs that are gone
  (the protocol takes removed URLs too, so an engine drops them sooner). With no
  previous generation left (the first build, or a retry after the clean-up removed
  it), every URL is sent. `:all` sends every URL. Each host gets at most
  `max_urls_per_host/0`; `truncated` says the list was cut.
  """
  @spec submissions(Ecto.UUID.t(), :changed | :all, String.t()) :: [submission()]
  def submissions(generation, mode, key) do
    new_files = generation |> Store.list_files() |> xml_files()

    previous =
      if mode == :changed, do: Store.previous_published_generation(generation)

    {read_new, read_old} =
      case previous do
        nil -> {new_files, []}
        previous -> changed_files(new_files, previous |> Store.list_files() |> xml_files())
      end

    new_entries = Enum.flat_map(read_new, &(&1 |> read() |> url_entries()))
    old_entries = Enum.flat_map(read_old, &(&1 |> read() |> url_entries()))

    seen = MapSet.new(old_entries)
    new_locs = MapSet.new(new_entries, &elem(&1, 0))

    updated = for {loc, _} = entry <- new_entries, not MapSet.member?(seen, entry), do: loc
    removed = for {loc, _} <- old_entries, not MapSet.member?(new_locs, loc), do: loc

    (updated ++ removed)
    |> Enum.uniq()
    |> group_by_host(key)
  end

  defp xml_files(files), do: Enum.filter(files, &String.ends_with?(&1.name, ".xml"))

  # The new files to read (content changed or new) and the old ones to compare them
  # with (the changed ones' previous versions and the files that are gone). A file
  # reused by hash is the same bytes: never read. A URL cannot move into a file that
  # is unchanged, so comparing the changed files alone is enough.
  defp changed_files(new_files, old_files) do
    old_by_name = Map.new(old_files, &{{&1.host, &1.name}, &1})
    new_names = MapSet.new(new_files, &{&1.host, &1.name})

    changed =
      Enum.reject(new_files, fn file ->
        case Map.get(old_by_name, {file.host, file.name}) do
          %{content_hash: hash} -> hash == file.content_hash
          nil -> false
        end
      end)

    previous_versions =
      for file <- changed, old = Map.get(old_by_name, {file.host, file.name}), do: old

    gone = Enum.reject(old_files, &MapSet.member?(new_names, {&1.host, &1.name}))

    {changed, previous_versions ++ gone}
  end

  defp read(%{content_hash: hash}) do
    case Store.fetch_gzip(hash) do
      {:ok, gzip} -> :zlib.gunzip(gzip)
      :error -> ""
    end
  end

  @doc """
  The `{loc, lastmod}` of each `<url>` of a `<urlset>` document (`lastmod` is `nil`
  when absent). A `<sitemapindex>` has no `<url>` and gives `[]`.
  """
  @spec url_entries(binary()) :: [{String.t(), String.t() | nil}]
  def url_entries(xml) when is_binary(xml) do
    for [_, block] <- Regex.scan(@url_block, xml),
        [_, loc] <- [Regex.run(@loc, block) || [nil, nil]],
        is_binary(loc) do
      lastmod =
        case Regex.run(@lastmod, block) do
          [_, value] -> String.trim(value)
          nil -> nil
        end

      # Copies: a `loc` cut out of the document would keep the whole document
      # (up to 50 MB a file) in memory for as long as the job holds its URLs.
      {loc |> String.trim() |> unescape_xml() |> :binary.copy(), copy(lastmod)}
    end
  end

  defp copy(nil), do: nil
  defp copy(text), do: :binary.copy(text)

  defp unescape_xml(text) do
    text
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
  end

  defp group_by_host(urls, key) do
    urls
    |> Enum.flat_map(fn url ->
      case URI.parse(url) do
        %URI{scheme: scheme, host: host} = uri when scheme in ["http", "https"] and host != nil ->
          [{origin(uri), host, url}]

        _ ->
          []
      end
    end)
    |> Enum.group_by(fn {origin, host, _} -> {origin, host} end, &elem(&1, 2))
    |> Enum.sort()
    |> Enum.flat_map(fn {{origin, host}, list} ->
      truncated = length(list) > @max_urls * @max_requests_per_host

      list
      |> Enum.take(@max_urls * @max_requests_per_host)
      |> Enum.chunk_every(@max_urls)
      |> Enum.map(
        &%{host: host, key_location: origin <> key_path(key), urls: &1, truncated: truncated}
      )
    end)
  end

  defp origin(%URI{scheme: scheme, host: host, port: port}) do
    default? = (scheme == "https" and port == 443) or (scheme == "http" and port == 80)
    if default? or is_nil(port), do: "#{scheme}://#{host}", else: "#{scheme}://#{host}:#{port}"
  end

  @doc """
  True when the host router sends the root key file path to the kit's controller (or
  when no router can be found, which leaves it to the engine to say). A host whose
  `phoenix_kit_routes(root: ...)` leaves out `:sitemap` has no key file at the root.
  """
  @spec key_file_routed?(String.t(), String.t()) :: boolean()
  def key_file_routed?(key, host) do
    case RouteResolver.get_router() do
      nil ->
        true

      router ->
        match?(
          %{plug: PhoenixKit.Modules.Sitemap.Web.Controller, plug_opts: :indexnow_key},
          Phoenix.Router.route_info(router, "GET", key_path(key), host)
        )
    end
  rescue
    _ -> true
  end

  # ── The last submission ─────────────────────────────────────────────

  @doc """
  Records the result of a submission and tells open admin pages. `result` has
  `"status"` (`"sent"` or `"failed"`), `"url_count"`, `"hosts"`, `"message"` and
  `"truncated"`; the time is added here.
  """
  @spec record(map()) :: :ok
  def record(result) when is_map(result) do
    result = Map.put(result, "at", DateTime.utc_now() |> DateTime.to_iso8601())
    Settings.update_json_setting(@last_submission_key, result, history: false)

    try do
      PubSubManager.broadcast("sitemap:updates", {:indexnow_submitted, result})
    rescue
      _ -> :ok
    end

    :ok
  rescue
    error ->
      Logger.warning("Sitemap: IndexNow result not recorded: #{Exception.message(error)}")
      :ok
  end

  @doc "The last recorded submission, or `nil`."
  @spec last_submission() :: map() | nil
  def last_submission do
    case Settings.get_json_setting(@last_submission_key, nil) do
      %{} = result -> result
      _ -> nil
    end
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end
end
