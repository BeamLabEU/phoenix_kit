defmodule PhoenixKit.Supervisor do
  @moduledoc """
  Supervisor for all PhoenixKit workers.
  """
  use Supervisor

  alias PhoenixKit.API.Approvals.MenuCache, as: ApprovalsMenuCache
  alias PhoenixKit.API.OAuth.Cimd
  alias PhoenixKit.API.OAuth.RequestLog
  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Modules.Storage.BucketLog
  alias PhoenixKit.Modules.Storage.TempFiles

  alias PhoenixKit.Modules.Storage.Workers.{
    ChecksumBackfillJob,
    LocationBackfillJob,
    ReconcileJob
  }

  alias PhoenixKitWeb.Plugs.HostLocale

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    # A primary Logger filter, so the host's endpoint needs no option for it.
    RequestLog.install()
    # The URL of a LiveView mount, for `PhoenixKitWeb.Plugs.HostLocale`'s on_mount.
    HostLocale.attach_mount_uri()
    update_mode = Application.get_env(:phoenix_kit, :update_mode, false)
    children = build_children(update_mode)
    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc false
  # The once-per-boot Oban checks the `:oban_queue_check` child runs: declared
  # queues this node does not run, and an Oban schema behind the Oban library.
  # Named (not an anonymous fn in the child list) so the wiring is testable;
  # `:delay` and `:oban` are for tests.
  @spec oban_boot_checks(keyword()) :: :ok
  def oban_boot_checks(opts \\ []) do
    Process.sleep(Keyword.get(opts, :delay, :timer.seconds(10)))
    oban = Keyword.take(opts, [:oban])
    PhoenixKit.ObanQueues.warn_about_missing_queues(oban)
    PhoenixKit.ObanSchema.warn_if_behind(oban)
  end

  # Minimal set of children needed when running mix phoenix_kit.update.
  # Skips Dashboard.Registry, OAuthConfigLoader, module workers, and presence
  # so the update task only needs 1-2 DB connections for migrations.
  # Settings cache starts with NO warmer — all Settings functions return nil/%{}
  # in update_mode anyway, so warming would just spam warnings every 10 s.
  defp build_children(true = _update_mode) do
    [
      PhoenixKit.PubSub.Manager,
      {PhoenixKit.Cache.Registry, []},
      PhoenixKit.ModuleRegistry,
      Supervisor.child_spec(
        {PhoenixKit.Cache, name: :settings},
        id: :settings_cache
      ),
      PhoenixKit.Users.RateLimiter.Backend
    ]
  end

  # Full set of children for normal application operation.
  defp build_children(false = _update_mode) do
    [
      PhoenixKit.PubSub.Manager,
      PhoenixKit.Admin.SimplePresence,
      # Keyfob QR device-handoff login store (ETS) — holds pending sign-in
      # requests and one-time login tokens for PhoenixKit.Users.QrLogin.
      Keyfob.Store.ETS,
      {PhoenixKit.Cache.Registry, []},
      # Module registry — must start before Dashboard.Registry so module tabs are available
      PhoenixKit.ModuleRegistry,
      # Settings cache starts BEFORE Dashboard.Registry so enabled?/0 calls hit the cache
      # instead of making individual DB queries per module at startup.
      # `ttl:` bounds how long a setting written OUTSIDE this node stays invisible
      # — a `mix run` script, a second web node without distributed Erlang, a
      # console. Cache invalidation is in-process, so without it those writes were
      # never seen until a restart. Five minutes: settings are admin-rare writes,
      # so this bounds staleness without meaningfully increasing database load.
      #
      # ⚠️ This is only safe because `get_settings_cached/2` fills on miss. It did
      # not, and with no TTL nothing ever expired to expose that — the first
      # expiry wave would have left OAuth credentials and date formats reading
      # `nil` site-wide.
      Supervisor.child_spec(
        {PhoenixKit.Cache,
         name: :settings,
         sync_init: true,
         ttl: :timer.minutes(5),
         warmer: &PhoenixKit.Settings.warm_cache_data/0},
        id: :settings_cache
      ),
      # Whether a user may see a TRASHED file's variants
      # (`FileController.authorize_trashed_read/1`), for a few seconds. A Trash
      # tab renders every thumbnail through `/file/...`, and building the answer
      # is a role query plus a permission load per image — the cache turns a
      # grid's burst into one. The TTL bounds how long a revoked "media"
      # permission keeps admitting trashed thumbnails; the page already
      # rendered, and the browser's own image cache, outlast it anyway.
      Supervisor.child_spec(
        {PhoenixKit.Cache, name: :trashed_file_access, ttl: :timer.seconds(5)},
        id: :trashed_file_access_cache
      ),
      # Known devices whose missing country was looked up again in the last day
      # (`PhoenixKit.Users.LoginAlerts`), so an address that never resolves is
      # not asked about at every sign-in.
      Supervisor.child_spec(
        {PhoenixKit.Cache, name: :login_country_lookups, ttl: :timer.hours(24)},
        id: :login_country_lookups_cache
      ),
      # The host's `/llms.txt` sections (`llms_txt_sections`), per host and locale; each entry
      # carries its own expiry (`PhoenixKit.Modules.Crawlers.LlmsTxt`).
      Supervisor.child_spec(
        {PhoenixKit.Cache, name: :llms_txt_sections, ttl: :timer.minutes(5)},
        id: :llms_txt_sections_cache
      ),
      # API key rows (`PhoenixKit.API.Keys`), for 60 seconds, so that verifying a
      # bearer token is not a query per request. Owner rights are never cached.
      # The second child drops a row when another node revokes or rotates the key.
      Supervisor.child_spec(
        {PhoenixKit.Cache, name: :api_keys, ttl: :timer.seconds(60)},
        id: :api_keys_cache
      ),
      PhoenixKit.API.Keys.Cache,
      # What the admin menu shows about approvals (the entry, the per-viewer count),
      # read on every render of an admin page; emptied on every node by any approval
      # change (`PhoenixKit.API.Approvals.MenuCache`), and the TTL bounds the rest.
      Supervisor.child_spec(
        {PhoenixKit.Cache,
         name: ApprovalsMenuCache.cache_name(),
         ttl: ApprovalsMenuCache.ttl(),
         max_size: ApprovalsMenuCache.max_size()},
        id: :api_approvals_menu_cache
      ),
      ApprovalsMenuCache,
      # Storage processing's temp files: who owns each job's temp directory on
      # this node, and the hourly sweep of what killed jobs left behind
      # (`PhoenixKit.Modules.Storage.TempFiles`). Per node: the temp dir is.
      {Registry, keys: :unique, name: TempFiles.registry()},
      TempFiles.Sweeper,
      # Dashboard tab registry for user dashboard navigation.
      # Starts after settings_cache so module enabled? checks hit cache rather than DB.
      PhoenixKit.Dashboard.Registry,
      # Grant the Admin role any permission keys it has never been auto-granted
      # before (newly installed feature modules, new sub-permissions). Per-key
      # settings flags make an Owner's revocation stick across restarts. Runs
      # after ModuleRegistry (key discovery) and the settings cache (flag
      # reads); idempotent and a silent no-op when the table doesn't exist yet.
      # A key whose grant hits a database error is retried with a backoff, and
      # `Permissions.await_admin_grants/1` lets a host wait for the result.
      # Modules registered at runtime (ModuleRegistry.register/1) are picked
      # up on the next boot.
      PhoenixKit.Users.Permissions.AdminGrants,
      # Once per boot: say which declared Oban queues this node does not run
      # (see PhoenixKit.ObanQueues). Delayed, because the host usually starts
      # Oban after PhoenixKit; best-effort and silent when Oban is absent, in
      # testing mode, or deliberately runs no queues on this node. The same
      # pass says when the running Oban's schema is behind the Oban library
      # (one catalog query; see PhoenixKit.ObanSchema) — for hosts that never
      # run `mix phoenix_kit.update`, where unique inserts would otherwise fail
      # with nothing pointing at the cause.
      %{
        id: :oban_queue_check,
        start: {Task, :start_link, [__MODULE__, :oban_boot_checks, []]},
        restart: :temporary
      },
      # Once per boot: while there is no active Owner, replace the one-time
      # setup token and log the link that registers the Owner (see
      # PhoenixKit.Users.Setup). Delayed a little so the line lands after the
      # endpoint's own start-up lines; silent under `first_owner: :open`, in
      # tests, and when the database cannot be read.
      %{
        id: :first_owner_setup,
        start: {Task, :start_link, [PhoenixKit.Users.Setup, :announce_at_boot, []]},
        restart: :temporary
      },
      # Once per boot: queue the storage location backfill (V204) while any
      # stored object has no location row, and the checksum backfill while
      # any file still has the upload API's old MD5 checksum, and the storage
      # reconciler (V205) while any file is not where its library's profile
      # wants it. Delayed for the same reason as the queue check above; the
      # daily trash prune queues them too, and only one pending run of each
      # exists at a time.
      Supervisor.child_spec(
        {Task,
         fn ->
           Process.sleep(:timer.seconds(30))
           LocationBackfillJob.maybe_enqueue()
           ChecksumBackfillJob.maybe_enqueue()
           ReconcileJob.maybe_enqueue()
         end},
        id: :storage_location_backfill
      ),
      # Normalize legacy admin_languages setting into unified languages_config
      # Runs once after settings cache is warmed; idempotent no-op if already migrated
      Supervisor.child_spec(
        {Task,
         fn ->
           try do
             Languages.normalize_language_settings()
             # Languages is core, not a registered module, so the registry's
             # boot-time `migrate_legacy/0` sweep no longer reaches it.
             Languages.migrate_legacy()
           rescue
             error ->
               require Logger

               Logger.error(
                 "[PhoenixKit] Failed to normalize language settings at startup: #{inspect(error)}"
               )
           catch
             :exit, reason ->
               require Logger

               Logger.error(
                 "[PhoenixKit] Language settings migration exited at startup: #{inspect(reason)}"
               )
           end
         end},
        id: :normalize_languages
      ),
      # Rate limiter backend MUST be started before any authentication requests
      PhoenixKit.Users.RateLimiter.Backend,
      # Task supervisor for fire-and-forget background work (e.g. stale fixer)
      {Task.Supervisor, name: PhoenixKit.TaskSupervisor},
      # PhoenixKit Console live view: one live socket per console link (`ConsoleAgent.Live`).
      {Registry, keys: :unique, name: PhoenixKit.ConsoleAgent.LiveRegistry},
      {DynamicSupervisor, name: PhoenixKit.ConsoleAgent.LiveSupervisor, strategy: :one_for_one},
      # The downloads of OAuth client metadata documents (`PhoenixKit.API.OAuth.Cimd`). How many
      # run at once is the setting `api_oauth_cimd_concurrency`; `max_children` is the hard stop.
      Supervisor.child_spec(
        {Task.Supervisor,
         name: PhoenixKit.API.OAuth.FetchSupervisor, max_children: Cimd.max_concurrency()},
        id: :oauth_fetch_tasks
      ),
      Supervisor.child_spec(
        {Task.Supervisor, name: BucketLog.task_supervisor(), max_children: 4},
        id: :bucket_log_tasks
      ),
      # OAuth config loader - now guaranteed to have critical settings in cache
      PhoenixKit.Workers.OAuthConfigLoader
    ] ++
      PhoenixKit.ModuleRegistry.static_children()
  end
end
