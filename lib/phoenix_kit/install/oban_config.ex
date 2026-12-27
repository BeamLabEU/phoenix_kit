defmodule PhoenixKit.Install.CoreCronWorkers do
  @moduledoc false
  # Always compiled (even when optional `:igniter` is absent in `:prod`), so
  # `mix phoenix_kit.doctor` always knows every core cron worker PhoenixKit
  # expects without depending on `PhoenixKit.Install.ObanConfig`.

  @worker_cron_entries [
    # In the generated crontab since April 2026 but never backfilled, so a host
    # that installed earlier never ran them. PruneTrashJob is more than the trash
    # purge: it is also what queues the storage backfills and the reconciler
    # (`ReconcileJob`) while they have work left, so without it a host's storage
    # profiles are never reconciled.
    {"0 3 * * *", "PhoenixKit.Modules.Storage.Workers.PruneTrashJob"},
    {"0 4 * * *", "PhoenixKit.Notifications.PruneWorker"},
    # Documented as running daily since the activity log shipped, yet it was in
    # no crontab at all — not the generated one, not this list. It deletes nothing
    # until `activity_prune_enabled` is "true"; then entries older than
    # `activity_retention_days` (default 90), permanent ones excepted.
    {"10 4 * * *", "PhoenixKit.Activity.PruneWorker"},
    {"30 4 * * *", "PhoenixKit.Users.Referrals.PruneWorker"},
    # Shipped in 2.31.0. Prunes failed sign-in buckets once
    # `login_attempt_prune_enabled` is on (off by default).
    {"45 4 * * *", "PhoenixKit.Users.LoginAttemptsPruneWorker"},
    # Job runs (2.48.0). Without the sweeper an existing host never rescues a run
    # whose batch died. The prune deletes nothing until `job_runs_prune_enabled`.
    {"*/5 * * * *", "PhoenixKit.Jobs.SweepWorker"},
    {"15 4 * * *", "PhoenixKit.Jobs.PruneWorker"},
    # The bucket log (V208). Pruned only once `bucket_log_prune_enabled` is on.
    {"20 4 * * *", "PhoenixKit.Modules.Storage.Workers.BucketLogPruneWorker"},
    # The dangerous-operation flow of the machine API (V220). Without the prune the idempotency
    # and confirmation tables grow for the life of the install, and without the expiry
    # worker a pending approval is never expired and an interrupted one never failed.
    {"35 4 * * *", "PhoenixKit.API.Idempotency.PruneWorker"},
    {"*/5 * * * *", "PhoenixKit.API.Confirm.ExpiryWorker"},
    {"40 4 * * *", "PhoenixKit.API.Confirm.PruneWorker"},
    {"50 4 * * *", "PhoenixKit.API.OAuth.PruneWorker"},
    # The cross-domain handoff's token rows (V236). Without the prune the table grows for the
    # life of the install.
    {"55 4 * * *", "PhoenixKit.Handoff.PruneWorker"}
  ]

  @spec worker_cron_entries() :: [{String.t(), String.t()}]
  def worker_cron_entries, do: @worker_cron_entries

  @spec required_kit_cron_workers() :: [String.t()]
  def required_kit_cron_workers do
    Enum.uniq(
      [
        "PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker",
        "PhoenixKit.Notifications.DigestWorker"
      ] ++
        Enum.map(@worker_cron_entries, &elem(&1, 1))
    )
  end
end

# Igniter-only helper: every caller is a `mix phoenix_kit.*` igniter task,
# which is itself guarded the same way. Igniter is an OPTIONAL dependency
# (see mix.exs), so a host that scopes it to `only: [:dev, :test]` compiles
# :prod without it — unguarded, this module emitted a wall of
# "Igniter.X is undefined" warnings on every production build.
if Code.ensure_loaded?(Igniter) do
  defmodule PhoenixKit.Install.ObanConfig do
    @moduledoc """
    Handles Oban configuration for PhoenixKit installation.

    This module provides functionality to:
    - Configure Oban for background job processing
    - Set up required queues (default, file_processing)
    - Add Oban.Plugins.Pruner for job cleanup
    - Add Oban to application supervisor tree
    - Ensure configuration exists during updates
    """
    use PhoenixKit.Install.IgniterCompat

    # Mix functions only available at compile-time during installation
    @dialyzer {:nowarn_function, ensure_queue: 4}
    @dialyzer {:nowarn_function, ensure_declared_queues: 3}
    @dialyzer {:nowarn_function, insert_queue: 4}
    @dialyzer {:nowarn_function, ensure_scheduled_jobs_queue: 2}
    @dialyzer {:nowarn_function, ensure_cron_plugin: 2}
    @dialyzer {:nowarn_function, ensure_digest_cron_entries: 2}
    @dialyzer {:nowarn_function, add_digest_entries_to_crontab: 3}
    @dialyzer {:nowarn_function, ensure_worker_cron_entries: 2}
    @dialyzer {:nowarn_function, drop_retired_cron_entries: 2}
    @dialyzer {:nowarn_function, ensure_module_cron_entries: 4}
    @dialyzer {:nowarn_function, declared_module_crons: 0}
    @dialyzer {:nowarn_function, ensure_cron_entries: 5}
    @dialyzer {:nowarn_function, add_worker_entries_to_crontab: 4}
    @dialyzer {:nowarn_function, note_switched_off: 1}
    @dialyzer {:nowarn_function, ensure_pruner_max_age: 2}
    @dialyzer {:nowarn_function, ensure_lifeline_plugin: 2}
    @dialyzer {:nowarn_function, maybe_raise_lifeline_rescue_after: 1}
    @dialyzer {:nowarn_function, add_cron_plugin_to_plugins: 2}
    @dialyzer {:nowarn_function, queue_manual_notice: 4}
    @dialyzer {:nowarn_function, lifeline_manual_notice: 2}
    @dialyzer {:nowarn_function, scheduled_posts_job_manual_notice: 3}
    @dialyzer {:nowarn_function, worker_entries_manual_notice: 3}
    @dialyzer {:nowarn_function, digest_entries_manual_notice: 3}
    @dialyzer {:nowarn_function, cron_plugin_manual_notice: 2}
    @dialyzer {:nowarn_function, pruner_manual_notice: 0}
    @dialyzer {:nowarn_function, manual_notice: 2}
    @dialyzer {:nowarn_function, apply_pruner_max_age: 2}
    @dialyzer {:nowarn_function, ensure_pruner_in: 3}
    @dialyzer {:nowarn_function, note_declined: 1}
    @dialyzer {:nowarn_function, note_unverified: 1}
    @dialyzer {:nowarn_function, refused: 4}
    @dialyzer {:nowarn_function, report_update: 2}
    @dialyzer {:nowarn_function, report_update: 3}
    @dialyzer {:nowarn_function, note_nested_block: 2}
    @dialyzer {:nowarn_function, ensure_cron_steps: 2}
    @dialyzer {:nowarn_function, report_scheduled: 2}
    @dialyzer {:nowarn_function, add_lifeline_plugin: 2}
    @dialyzer {:nowarn_function, update_content: 2}
    @dialyzer {:nowarn_function, update_content_quiet: 2}
    @dialyzer {:nowarn_function, patched_content: 4}
    @dialyzer {:nowarn_function, patch_oban_config: 2}

    alias Igniter.Libs.Phoenix
    alias Igniter.Project.Application
    alias PhoenixKit.Install.ConfigSplice
    alias PhoenixKit.Install.ConfigVerify
    alias PhoenixKit.Install.CoreCronWorkers
    alias PhoenixKit.Install.IgniterHelpers
    alias PhoenixKit.Install.PatchLedger
    alias PhoenixKit.Migrations.Repair.Environment

    # Lifeline rescues purely by elapsed time, with no check that the node
    # executing the job is still alive, so rescue_after must stay above the
    # longest job a host can legitimately run or that job is rescued mid-flight
    # and executes a second time concurrently. 60 minutes is Oban's own default;
    # 50 is the longest job timeout a PhoenixKit package ships (phoenix_kit_seo's
    # sitemap build; core's own longest is Storage.Jobs.Reconcile at 30), and is
    # therefore the floor at or below which an existing entry gets raised rather
    # than left alone.
    @lifeline_rescue_after_minutes 60
    @lifeline_min_rescue_after_minutes 50

    # The words every comment written above a switched-off module's entry holds.
    @switched_off_words "off when this was added: the job is expected to do nothing until"

    @doc """
    Adds or verifies Oban configuration.

    This function ensures that Oban is properly configured for PhoenixKit's
    background job processing, including:
    1. Repo configuration (auto-detected from PhoenixKit config)
    2. Required queues for file processing
    3. Pruner plugin for automatic job cleanup

    ## Parameters
    - `igniter` - The igniter context

    ## Returns
    Updated igniter with Oban configuration and notices.
    """
    def add_oban_configuration(igniter, prefix \\ nil) do
      config_existed? = oban_config_exists?(igniter)
      {igniter, result} = patch_oban_config(igniter, prefix)

      igniter
      |> report_patch(result)
      |> manual_block_on_failure(result, config_existed?)
      |> Igniter.assign(:phoenix_kit_oban_patch, result)
      |> maybe_warn_missing_oban_prefix(prefix)
    end

    @doc """
    Whether the given config content has a `config :app, Oban` block that
    lacks a `prefix:` key.

    Scoped to the Oban block on purpose: a whole-file scan is defeated by
    the `config :phoenix_kit, prefix: "..."` entry (which matches a naive
    `prefix:` grep) and false-positives on unrelated config. Any `prefix:`
    inside the block counts — including computed values like
    `System.get_env(...)`. Returns false when the content has no Oban
    block at all (nothing to judge).
    """
    @spec oban_block_missing_prefix?(String.t()) :: boolean()
    def oban_block_missing_prefix?(content) when is_binary(content) do
      case Regex.scan(
             ~r/config\s+:\w+,\s+Oban\b(.*?)(?=\n(?:config\s|import_config\s)|\z)/s,
             strip_comment_lines(content)
           ) do
        [] -> false
        blocks -> Enum.all?(blocks, fn [_, body] -> not String.contains?(body, "prefix:") end)
      end
    end

    # Drops comment-only lines before block scanning — otherwise a
    # commented-out example Oban block can false-positive a "missing
    # prefix" warning for a file with no active block, or a commented block
    # that happens to mention `prefix:` can mask a genuinely unprefixed
    # active block (false negative, defeating the check).
    defp strip_comment_lines(content) do
      content
      |> String.split("\n")
      |> Enum.reject(&String.starts_with?(String.trim(&1), "#"))
      |> Enum.join("\n")
    end

    # Existing Oban configs on a prefixed install must carry prefix: — the
    # migrations put oban_jobs into the named schema, and without the option
    # Oban looks for public.oban_jobs. add_oban_config only injects prefix:
    # into freshly generated blocks, so warn about pre-existing ones. Reads
    # from disk (the igniter buffer isn't flushed yet), which is exactly
    # right: a freshly generated block isn't on disk and produces no
    # false warning.
    defp maybe_warn_missing_oban_prefix(igniter, prefix) when prefix in [nil, "public"],
      do: igniter

    defp maybe_warn_missing_oban_prefix(igniter, prefix) do
      contents =
        ["config/config.exs", "config/runtime.exs"]
        |> Enum.filter(&File.exists?/1)
        |> Enum.map(&File.read!/1)

      has_block? = fn content ->
        Regex.match?(~r/config\s+:\w+,\s+Oban\b/, strip_comment_lines(content))
      end

      any_block = Enum.any?(contents, has_block?)

      any_block_with_prefix =
        Enum.any?(contents, fn content ->
          has_block?.(content) and not oban_block_missing_prefix?(content)
        end)

      if any_block and not any_block_with_prefix do
        Igniter.add_warning(igniter, """
        Your existing Oban config appears to lack this install's schema prefix.
        PhoenixKit's Oban tables live in the "#{prefix}" schema — add:

          config :your_app, Oban,
            prefix: "#{prefix}",
            ...
        """)
      else
        igniter
      end
    rescue
      _ -> igniter
    end

    @doc """
    Checks if Oban configuration exists in config.exs.

    ## Parameters
    - `igniter` - The igniter context for detecting parent app name

    ## Returns
    Boolean indicating if configuration exists.
    """
    def oban_config_exists?(igniter) do
      config_path = "config/config.exs"
      app_name = IgniterHelpers.get_parent_app_name(igniter)

      if File.exists?(config_path) do
        content = File.read!(config_path)
        lines = String.split(content, "\n")

        # Check for active (non-commented) Oban configuration with parent app namespace
        has_oban_config =
          Enum.any?(lines, fn line ->
            trimmed = String.trim(line)
            # Not a comment and contains config :app_name, Oban
            !String.starts_with?(trimmed, "#") and
              String.contains?(line, "config :#{app_name}, Oban")
          end)

        has_queues =
          Enum.any?(lines, fn line ->
            trimmed = String.trim(line)
            # Not a comment and contains queues:
            !String.starts_with?(trimmed, "#") and String.contains?(line, "queues:")
          end)

        has_oban_config and has_queues
      else
        false
      end
    rescue
      _ -> false
    end

    # A block that could not be ADDED leaves the host without Oban: spell out
    # the whole block to paste.
    defp manual_block_on_failure(igniter, {:error, _}, false),
      do: add_manual_config_notice(igniter, get_repo_module(igniter))

    defp manual_block_on_failure(igniter, _result, _existed?), do: igniter

    @typedoc "What the Oban patch did to config.exs."
    @type patch_result ::
            {:ok, :added | :changed | :unchanged} | {:error, %{required(atom()) => term()}}

    @doc """
    The Oban patch of config.exs: adds the block when it is missing, or
    backfills an existing one (queues, cron, Pruner, Lifeline — see
    `update_content/2`). Returns the igniter and what happened:

      * `{:ok, :added}` — a new block was written;
      * `{:ok, :changed}` / `{:ok, :unchanged}` — an existing block;
      * `{:error, reason}` — nothing was written: the edited text would not
        parse, or the edit raised. `reason` has `:file`, `:line`, `:message`
        and `:snippet`; the problem is also listed in the closing manual-steps
        summary.

    The new text is parsed BEFORE it reaches the file, and the outcome is
    reported in exactly one line by the caller (`report_patch/2`), so a run
    can no longer print a failure and a success for the same edit.
    """
    @spec patch_oban_config(Igniter.t(), String.t() | nil) :: {Igniter.t(), patch_result()}
    def patch_oban_config(igniter, prefix) do
      app_name = IgniterHelpers.get_parent_app_name(igniter)
      repo_module = get_repo_module(igniter)
      path = "config/config.exs"

      try do
        igniter = Igniter.include_or_create_file(igniter, path, "import Config\n")
        content = igniter.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)

        {outcome, candidate} = patched_content(content, app_name, repo_module, prefix)

        case parse_check(candidate, content, path) do
          :ok when candidate == content ->
            {igniter, {:ok, :unchanged}}

          :ok ->
            igniter =
              Igniter.update_file(igniter, path, fn source ->
                Rewrite.Source.update(source, :content, candidate)
              end)

            {igniter, {:ok, outcome}}

          {:error, reason} ->
            {igniter, {:error, reason}}
        end
      rescue
        e ->
          {igniter,
           {:error, %{file: path, line: nil, message: Exception.message(e), snippet: nil}}}
      end
    end

    # The whole new config.exs text, and whether the block was added or an
    # existing one updated. Pure apart from the progress lines.
    defp patched_content(content, app_name, repo_module, prefix) do
      if oban_config_already_exists?(content, app_name) do
        Mix.shell().info("🔍 Updating existing Oban configuration for :#{app_name}...")
        {:changed, update_content_quiet(content, app_name)}
      else
        # Prefixed installs put oban_jobs into the named schema (V27), so Oban
        # must be pointed at it — without this it looks for public.oban_jobs.
        prefix_line = if prefix in [nil, "public"], do: "", else: "\n  prefix: \"#{prefix}\","

        oban_config =
          fresh_oban_config(
            app_name,
            repo_module,
            prefix_line <> notifier_line(repo_config(app_name, repo_module)),
            content
          )

        case find_import_config_location(content) do
          {:before_import, before_content, after_content} ->
            {:added, before_content <> oban_config <> "\n" <> after_content}

          :append_to_end ->
            {:added, content <> oban_config}
        end
      end
    end

    # A candidate that does not parse is refused with where it breaks. When
    # the file did not parse before the edit either, say so: the edit is not
    # the cause, and the fix is the host's.
    @doc false
    def parse_check(candidate, original, path) do
      case Code.string_to_quoted(candidate, columns: true) do
        {:ok, _} ->
          :ok

        {:error, {meta, message, token}} ->
          line = Keyword.get(meta, :line)
          broken_before? = match?({:error, _}, Code.string_to_quoted(original))

          {:error,
           %{
             file: path,
             line: line,
             message:
               format_parse_message(message, token) <>
                 if(broken_before?,
                   do: " (the file did not parse before PhoenixKit's edit either)",
                   else: ""
                 ),
             snippet: snippet(candidate, line)
           }}
      end
    end

    defp format_parse_message({prefix, suffix}, token), do: "#{prefix}#{token}#{suffix}"
    defp format_parse_message(message, token), do: "#{message}#{token}"

    defp snippet(_content, nil), do: nil

    defp snippet(content, line) do
      content
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.filter(fn {_text, n} -> n in (line - 2)..(line + 2)//1 end)
      |> Enum.map_join("\n", fn {text, n} ->
        marker = if n == line, do: ">", else: " "
        "#{marker} #{String.pad_leading(Integer.to_string(n), 4)} | #{text}"
      end)
    end

    @doc """
    The one line that reports `patch_oban_config/2`'s result (as an Igniter
    notice or warning). On `{:error, _}` the problem is also recorded for the
    closing manual-steps summary.
    """
    @spec report_patch(Igniter.t(), patch_result()) :: Igniter.t()
    def report_patch(igniter, {:ok, :added}) do
      Igniter.add_notice(
        igniter,
        "⚙️  Oban configuration added to config.exs (restart a running server to apply)"
      )
    end

    def report_patch(igniter, {:ok, :changed}) do
      Igniter.add_notice(
        igniter,
        "⚙️  Oban configuration updated in config.exs (restart a running server to apply)" <>
          pending_suffix()
      )
    end

    def report_patch(igniter, {:ok, :unchanged}) do
      Igniter.add_notice(igniter, "✅ Oban configuration already up to date" <> pending_suffix())
    end

    def report_patch(igniter, {:error, reason}) do
      where = if reason.line, do: "#{reason.file}:#{reason.line}", else: reason.file

      record_manual_step(
        "The Oban configuration in #{where} was NOT updated: #{reason.message}",
        List.wrap(reason.snippet) ++
          ["Fix the file and run mix phoenix_kit.update again; nothing else was skipped."]
      )

      Igniter.add_warning(
        igniter,
        "⚠️  Oban configuration NOT updated (#{where}): #{reason.message}" <>
          if(reason.snippet, do: "\n" <> reason.snippet, else: "") <>
          "\n   Left as it was; listed again at the end of the update."
      )
    end

    defp pending_suffix do
      case manual_step_count() do
        0 -> ""
        n -> " — #{n} step(s) need you, listed at the end of the update"
      end
    end

    @doc """
    The `notifier:` line for a freshly written Oban block, given the repo's
    config as Mix has loaded it.

    Oban's default notifier is LISTEN/NOTIFY on the Postgres connection, which
    a transaction pooler (PgBouncer) breaks silently: jobs still run, but
    queue pause/resume/scale signals and cross-node wake-ups are dropped. When
    the repo config looks pooled (`Environment.classify_config/1`: a non-5432
    port, or a host named like a pooler) the block gets
    `notifier: Oban.Notifiers.PG`, which carries the signals over Erlang
    distribution instead and is never worse behind a pooler. Otherwise it
    gets a comment saying when to switch, because a repo configured only in
    `runtime.exs` is invisible here and the pooler may still be there.
    """
    @spec notifier_line(keyword() | nil) :: String.t()
    def notifier_line(repo_config) do
      if is_list(repo_config) and Environment.classify_config(repo_config) == :maybe_pooled do
        "\n  # Your repo looks like it goes through a connection pooler. Oban's" <>
          "\n  # default notifier (Postgres LISTEN/NOTIFY) loses its signals behind" <>
          "\n  # a transaction pooler without any error, so use the PG notifier." <>
          "\n  notifier: Oban.Notifiers.PG,"
      else
        "\n  # Behind a transaction pooler (PgBouncer), Oban's default notifier" <>
          "\n  # (Postgres LISTEN/NOTIFY) silently drops pause/resume/scale signals." <>
          "\n  # If you run one, add: notifier: Oban.Notifiers.PG"
      end
    end

    # The repo's config as Mix loaded it (config/*.exs, not runtime.exs).
    defp repo_config(app_name, repo_module) do
      # `Application` is aliased to Igniter's in this module.
      Elixir.Application.get_env(:"#{app_name}", Module.concat([repo_module]))
    end

    # Built only for a config that does not exist yet: it asks the installed modules for
    # their queues and crons, and an update of an existing block has no use for either.
    #
    # `content` is the config.exs the block goes into: an inline
    # `# phoenix_kit:skip oban_queues:<name>` there still declines that queue.
    defp fresh_oban_config(app_name, repo_module, prefix_line, content) do
      """

      # Configure Oban for PhoenixKit background jobs.
      # Queues come from PhoenixKit and the installed modules (their
      # `oban_queues/0` declarations); `mix phoenix_kit.update` adds any a
      # later module declares, and never changes a limit you set here.
      # Limits are per node.
      config :#{app_name}, Oban,
        repo: #{repo_module},#{prefix_line}
        queues: [
      #{generated_queue_lines(nil, content)}
        ],
        plugins: [
          # Pruner: delete completed/discarded jobs after 30 days
          {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 30},
          # Lifeline: rescue jobs orphaned in :executing by a hard crash
          # (BEAM kill -9, OOM, node failure) back to :available so they
          # run again — without it, an orphaned job sits stuck forever.
          # rescue_after MUST stay above your longest-running job: Lifeline
          # rescues purely by elapsed time, with no check that the node is
          # still alive, so a job that legitimately runs longer is rescued
          # mid-flight and executes a second time concurrently. 60 minutes
          # is Oban's own default and above PhoenixKit's longest worker
          # timeout (phoenix_kit_seo's sitemap build, 50 min).
          #{lifeline_entry()},
          {Oban.Plugins.Cron,
           crontab: [
             {"* * * * *", PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker},
             {"0 3 * * *", PhoenixKit.Modules.Storage.Workers.PruneTrashJob},
             {"0 4 * * *", PhoenixKit.Notifications.PruneWorker},
             {"10 4 * * *", PhoenixKit.Activity.PruneWorker},
             {"30 4 * * *", PhoenixKit.Users.Referrals.PruneWorker},
             {"45 4 * * *", PhoenixKit.Users.LoginAttemptsPruneWorker},
             {"*/5 * * * *", PhoenixKit.Jobs.SweepWorker},
             {"15 4 * * *", PhoenixKit.Jobs.PruneWorker},
             {"20 4 * * *", PhoenixKit.Modules.Storage.Workers.BucketLogPruneWorker},
             {"35 4 * * *", PhoenixKit.API.Idempotency.PruneWorker},
             {"*/5 * * * *", PhoenixKit.API.Confirm.ExpiryWorker},
             {"40 4 * * *", PhoenixKit.API.Confirm.PruneWorker},
             {"50 4 * * *", PhoenixKit.API.OAuth.PruneWorker},
             {"55 4 * * *", PhoenixKit.Handoff.PruneWorker},
             {"0 * * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "hourly"}},
             {"0 */12 * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "12h"}},
             {"0 6 * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "daily"}},
             {"0 6 * * 1", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "weekly"}}#{generated_module_cron_lines()}
           ]}
        ]
      """
    end

    @doc """
    The whole backfill of an existing Oban block, on content: queues, cron
    plugin and entries, Pruner retention, Lifeline. Public so it can be tested
    against content strings.

    A block the host switched off is not a to-do list: `config :app, Oban, false`
    ends the phase with one line, and `plugins: false` skips every plugin step
    with one line (queues are still checked).
    """
    @spec update_content(String.t(), atom() | String.t()) :: String.t()
    def update_content(content, app_name) do
      updated = update_content_quiet(content, app_name)

      cond do
        ConfigSplice.oban_disabled?(content, app_name) ->
          updated

        ConfigSplice.option_off?(content, app_name, :plugins) ->
          report_update(content, updated, "queues checked; plugins are switched off")

        true ->
          report_update(content, updated)
      end
    end

    # The backfill without its closing line: the patch reports once, after
    # the result has parsed (`report_patch/2`).
    defp update_content_quiet(content, app_name) do
      cond do
        ConfigSplice.oban_disabled?(content, app_name) ->
          Mix.shell().info(
            "  ℹ️  Oban is disabled in this config (`config :#{app_name}, Oban, false`) — nothing to add"
          )

          content

        ConfigSplice.option_off?(content, app_name, :plugins) ->
          updated = ensure_declared_queues(content, app_name)

          Mix.shell().info(
            "  ℹ️  Oban plugins are switched off (`plugins: false`) — no cron, Lifeline or Pruner entries to add"
          )

          updated

        true ->
          # Every queue PhoenixKit or an installed module declares
          # (`PhoenixKit.ObanQueues`) is added when missing — an idle queue costs
          # nothing, and the reverse is the failure this exists to prevent: Oban
          # only fetches for queues the node lists, so a job enqueued into a
          # missing queue sits `available` forever (Pruner deletes terminal
          # states only) while the feature looks fine. A limit already present is
          # never changed.
          updated =
            content
            |> ensure_declared_queues(app_name)
            |> ensure_cron_steps(app_name)
            |> ensure_pruner_max_age(app_name)
            |> ensure_lifeline_plugin(app_name)

          note_nested_block(content, app_name)
          updated
      end
    end

    # A prod-only (or any environment's) `config :app, Oban` after the top-level
    # one is merged over it by Config: its `plugins:` replaces the top-level
    # one there. The updater edits the top-level block only.
    defp note_nested_block(content, app_name) do
      if ConfigSplice.nested_block_follows?(content, app_name) do
        Mix.shell().info(
          "  ℹ️  A nested `config :#{app_name}, Oban` for an environment follows; " <>
            "it may override `plugins:` there — check it"
        )
      end
    end

    # The cron plugin, digest and worker entries — or one line when the host has
    # `cron: false` and no Cron anywhere else.
    defp ensure_cron_steps(content, app_name) do
      if ConfigSplice.option_off?(content, app_name, :cron) and
           not cron_service?(content, app_name) do
        Mix.shell().info(
          "  ℹ️  Oban cron is switched off in config (`cron: false`) — no cron entries to add"
        )

        content
      else
        content
        |> drop_retired_cron_entries(app_name)
        |> ensure_cron_plugin(app_name)
        |> ensure_digest_cron_entries(app_name)
        |> ensure_worker_cron_entries(app_name)
        |> ensure_module_cron_entries(app_name)
      end
    end

    defp cron_service?(content, app_name) do
      case ConfigSplice.known_services(content, app_name) do
        {services, _unknown?} -> Oban.Cron in services
        :error -> false
      end
    end

    # The closing line of the phase. It must not say "up-to-date" while a step
    # is waiting for the host.
    defp report_update(content, updated, what \\ nil) do
      pending = manual_step_count()

      cond do
        pending > 0 ->
          Mix.shell().info(
            "⚠️  Oban configuration: #{pending} step(s) need you — listed again at the end of the update"
          )

        what != nil ->
          Mix.shell().info("✅ Oban configuration: #{what}")

        updated == content ->
          Mix.shell().info(
            "✅ Oban configuration already up-to-date (queues, cron plugin, pruner max_age, and Lifeline present)"
          )

        true ->
          Mix.shell().info(
            "✅ Updated Oban configuration (queues, cron plugin, pruner retention, Lifeline)"
          )
      end

      updated
    end

    @doc """
    Adds every declared queue (`PhoenixKit.ObanQueues.declared/1`) that a host's
    existing Oban block is missing.

    A block that runs no queues — `queues: false` or `queues: []`, a web-only
    node — is left exactly as it is, with one line saying so, rather than a
    "please add manually" error per queue. Conflicting declarations are
    reported, and the first one wins (PhoenixKit's own, then modules in a
    stable order).

    Public so it can be unit-tested against content strings; `declared` is
    injectable for the same reason.
    """
    @spec ensure_declared_queues(String.t(), atom() | String.t(), [map()] | nil) :: String.t()
    def ensure_declared_queues(content, app_name, declared \\ nil) do
      {declared, conflicts} =
        case declared do
          # Only the queues of packages that are installed: the fallback entry
          # for a package the host does not have (`ObanQueues.required/2`) is
          # a queue nothing can enqueue into.
          nil -> PhoenixKit.ObanQueues.resolve() |> then(fn {d, c} -> {required(d), c} end)
          list -> {list, []}
        end

      Enum.each(conflicts, fn conflict ->
        Mix.shell().error("  ⚠️  " <> PhoenixKit.ObanQueues.describe_conflict(conflict))
      end)

      if queues_disabled?(content, app_name) do
        Mix.shell().info(
          "  ℹ️  This node's Oban config runs no queues (queues: false or []); leaving it as is"
        )

        content
      else
        Enum.reduce(declared, content, fn spec, acc ->
          ensure_ledgered_queue(acc, app_name, Atom.to_string(spec.name), spec.limit)
        end)
      end
    end

    defp required(declared), do: PhoenixKit.ObanQueues.required(declared)

    # Declined by `--skip-patch`, by the ledger, or by an inline marker in the
    # config.exs the block is written into (the moduledoc's numbered list,
    # `PatchLedger.decision/4`, minus the steps about an edit already present).
    defp queue_declined?(%{name: name}, content) do
      id = "oban_queues:#{name}"
      PatchLedger.skip?(id) or PatchLedger.marker?(content, id) or PatchLedger.declined?(id)
    end

    defp queue_on_disk?(app_name, queue) do
      case File.read("config/config.exs") do
        {:ok, content} -> queue_configured?(content, app_name, queue)
        _ -> false
      end
    end

    # Each queue is patch `oban_queues:<name>` in `PhoenixKit.Install.PatchLedger`:
    # a queue the host removed after an earlier update, declined with
    # `--skip-patch`, or marked `# phoenix_kit:skip oban_queues:<name>` is not
    # added back. An existing queue is never removed or changed.
    defp ensure_ledgered_queue(content, app_name, queue, limit) do
      id = "oban_queues:" <> queue

      case PatchLedger.decide(id, queue_configured?(content, app_name, queue), content) do
        :present ->
          Mix.shell().info("  ℹ️  #{queue} queue already configured")
          content

        :apply ->
          updated = ensure_queue(content, app_name, queue, limit)

          # Recorded only if config.exs on disk shows it when the ledger is
          # written: this edit sits in Igniter's buffer until the run's
          # changes are accepted.
          if queue_configured?(updated, app_name, queue),
            do: PatchLedger.record(id, :applied, fn -> queue_on_disk?(app_name, queue) end)

          updated

        {:declined, reason} ->
          Mix.shell().info("  ↷ Left out the #{queue} queue (#{declined_why(id, reason)})")
          content
      end
    end

    defp declined_why(id, :flag), do: "--skip-patch #{id}"
    defp declined_why(id, :marker), do: "phoenix_kit:skip #{id} marker"
    defp declined_why(_id, :ledger), do: "declined in #{PatchLedger.file_name()}"

    defp declined_why(id, :removed),
      do: "removed after an earlier update; --repair-patch #{id} adds it back"

    @doc false
    # `queues: false`, `queues: []` — Oban's two spellings of "this node runs
    # no queues". Scoped to this app's Oban block, like `insert_queue/4`.
    def queues_disabled?(content, app_name) do
      case app_oban_block(content, app_name) do
        nil -> false
        # No start-of-line anchor: `config :app, Oban, repo: R, queues: false`
        # on one line is the same web-only node.
        block -> Regex.match?(~r/(?<![A-Za-z0-9_])queues:\s*(?:false\b|\[\s*\])/, block)
      end
    end

    @doc false
    # The queue lines of a freshly generated Oban block, one per declared
    # queue, with who asked for it. The comma goes BEFORE the comment — after
    # it, it would be part of the comment and the list would not parse.
    #
    # The default leaves out a queue the host declined (`--skip-patch oban_queues[:name]`,
    # `:declined` in `.phoenix_kit.exs`, or a `# phoenix_kit:skip oban_queues[:name]` marker
    # in `content`, the config.exs the block goes into): a missing block is required
    # configuration, its queues are not. A queue recorded as applied is written back, since
    # the whole block went, not that queue.
    def generated_queue_lines(declared \\ nil, content \\ nil) do
      declared =
        declared ||
          PhoenixKit.ObanQueues.declared()
          |> PhoenixKit.ObanQueues.required()
          |> Enum.reject(&queue_declined?(&1, content))

      last = length(declared) - 1

      declared
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {spec, index} ->
        comma = if index == last, do: "", else: ","
        "    #{spec.name}: #{spec.limit}#{comma}" <> queue_comment(spec)
      end)
    end

    @doc false
    # The crontab lines of the cron entries installed modules declare
    # (`PhoenixKit.ObanCrons`), each led by the comma that joins it to the entry above.
    # They sit at the indentation of the entries around them in the generated heredoc
    # (interpolated text keeps its spaces, the heredoc's own lines lose six).
    # A switched-off module's entry has a comment line saying so above it.
    # `declared` and `off` (`ObanCrons.switched_off/2`'s result) are injectable for tests.
    @spec generated_module_cron_lines(
            [{String.t(), module()}] | nil,
            %{module() => [String.t()]} | nil
          ) :: String.t()
    def generated_module_cron_lines(declared \\ nil, off \\ nil) do
      {declared, ask_off} = module_crons_to_write(declared, off)

      marked = ask_off.(Enum.map(declared, fn {_cron, worker} -> worker end))

      note_switched_off(
        for {_cron, worker} <- declared, names = marked[worker], do: {worker, names}
      )

      Enum.map_join(declared, "", fn {cron, worker} ->
        note =
          case marked do
            %{^worker => names} -> switched_off_comment(inspect(worker), names) <> "\n       "
            _ -> ""
          end

        ",\n       " <> note <> "{#{inspect(cron)}, #{inspect(worker)}}"
      end)
    end

    # The module entries, and how to ask which of a list of their workers belong to
    # switched-off modules only — asked about the entries about to be written, so a run
    # that adds nothing reads no settings.
    defp module_crons_to_write(nil, off) do
      {declared, owners} = declared_module_crons()

      {declared,
       fn workers -> off || PhoenixKit.ObanCrons.switched_off(Map.take(owners, workers)) end}
    end

    defp module_crons_to_write(declared, off), do: {declared, fn _workers -> off || %{} end}

    # The declared entries and who declares each worker, with the modules that disagree
    # reported on the error channel (install and update both come through here).
    defp declared_module_crons do
      {declared, conflicts, owners} = PhoenixKit.ObanCrons.declared_with_owners()

      Enum.each(conflicts, fn conflict ->
        Mix.shell().error("  ⚠️  " <> PhoenixKit.ObanCrons.describe_conflict(conflict))
      end)

      {declared, owners}
    end

    # Written on its own line above the entry. It names the worker, so that a note left
    # behind by a deleted entry still says which one it was about. `probe_in_comment?/2`
    # leaves these lines out, so a note as written here does not read as a declined entry
    # (one the host has edited is an ordinary comment).
    defp switched_off_comment(worker, names) do
      {verb, until} =
        case names do
          [_] -> {"was", "it is"}
          _ -> {"were", "one of them is"}
        end

      "# #{worker}: #{Enum.join(names, " and ")} #{verb} #{@switched_off_words} " <>
        "#{until} enabled"
    end

    # The regex source of a whole line that is such a comment, from its indentation to its
    # end, for the worker the source `worker` matches. A commented-out entry is not one.
    defp switched_off_note(worker) do
      "[ \\t]*#[ \\t]+" <>
        worker <>
        ": [^\\n]* (?:was|were) " <>
        @switched_off_words <> " (?:it is|one of them is) enabled[ \\t\\r]*"
    end

    # `entries` are `{worker, module_names}` about to be written for switched-off
    # modules. "Adding", not "Added": the file is written later, after the whole
    # candidate has parsed, and not at all on a dry run.
    defp note_switched_off([]), do: :ok

    defp note_switched_off(entries) do
      listed =
        Enum.map_join(entries, ", ", fn {worker, names} ->
          worker = if is_atom(worker), do: inspect(worker), else: worker
          "#{worker} (#{Enum.join(names, ", ")})"
        end)

      Mix.shell().info(
        "  ℹ️  Adding although their module is switched off: #{listed}. The job is expected " <>
          "to do nothing until the module is enabled; to decline an entry, comment its line out."
      )
    end

    defp queue_comment(%{owner: owner, kind: kind}) do
      who = PhoenixKit.ObanQueues.owner_label(owner)
      what = if kind, do: ", #{kind}", else: ""
      "   # #{who}#{what}"
    end

    # The one queue a host can be missing through no fault of its own.
    #
    # The ProcessScheduledJobsWorker crontab entry entered the generated config
    # on 2025-12-28 without the queue it runs in; the fresh-install block gained
    # `scheduled_jobs: 1` on 2026-03-05, released in 1.7.63. Every host that
    # installed in between got a per-minute cron entry firing into a queue
    # nothing runs, and no upgrade repaired it, because this is the upgrade path
    # and it had no helper for that queue — the other six queues did. One such
    # host was found 15 days in with 21,337 jobs stuck in :available, growing at
    # ~1,440/day, because Pruner only deletes terminal states.
    #
    @doc """
    Ensures the `scheduled_jobs` queue exists in a host's existing Oban config.

    Public for the same reason as `ensure_worker_cron_entries/2`: so it can be
    unit-tested directly against content strings.
    """
    @spec ensure_scheduled_jobs_queue(String.t(), atom() | String.t()) :: String.t()
    def ensure_scheduled_jobs_queue(content, app_name) do
      ensure_queue(content, app_name, "scheduled_jobs", 1)
    end

    @doc """
    Ensures `queue: limit` exists in a host's existing Oban `queues:` list.

    The shared implementation behind every `ensure_*_queue/2`. It was written
    for `scheduled_jobs` and generalised afterwards, because the six sibling
    helpers that predated it had each hand-rolled the same string surgery and
    reproduced the same six defects — and theirs are worse than the missing
    queue this repairs: a bad insert *corrupts* the host's `config.exs`.

    Public so it can be unit-tested directly against content strings.
    """
    @spec ensure_queue(String.t(), atom() | String.t(), String.t() | atom(), pos_integer()) ::
            String.t()
    def ensure_queue(content, app_name, queue, limit) when is_atom(queue) and not is_nil(queue),
      do: ensure_queue(content, app_name, Atom.to_string(queue), limit)

    def ensure_queue(content, app_name, queue, limit) when is_binary(queue) do
      if queue_configured?(content, app_name, queue) do
        Mix.shell().info("  ℹ️  #{queue} queue already configured")
        content
      else
        Mix.shell().info("  ➕ Adding #{queue} queue to Oban configuration...")
        insert_queue(content, app_name, queue, limit)
      end
    end

    # Comment lines go before the check, for the same reason
    # `oban_block_missing_prefix?/1` strips them and with a sharper edge here:
    # the failure path below prints "Please manually add: <queue>: <limit>",
    # so the exact line a host pastes in as a reminder-to-self is what would
    # otherwise convince the next run the queue is already there — leaving it
    # broken forever, quietly.
    #
    # ANY value counts, not only a bare integer or `[`: the limit is the host's
    # to write, and hosts write `default: String.to_integer(System.get_env(…))`,
    # a module attribute, a variable. Reading those as "absent" appended a
    # second entry, and a duplicate key is not a compile error: it survives
    # into `Oban.Config.normalize_queues/1`, and `Oban.Midwife` asserts
    # `{:ok, _}` on start_queue, so the second start returns
    # `{:error, {:already_started, _}}` and the host does not boot. That
    # mattered less while the list held only PhoenixKit's own queue names; it
    # now includes `default`, the one queue nearly every host already tunes.
    #
    # The lookbehind is what stops `notifications:` from being satisfied by a
    # host's own `push_notifications: 5` — an unanchored pattern reads any key
    # *ending* in the queue's name as the queue itself and skips the insert,
    # which is the missing-queue failure all over again. It replaces a
    # start-of-line anchor, which missed the second entry of
    # `default: 10, mailers: 20` written on one line.
    #
    # Scoped to THIS app's Oban block: in a config holding several apps' Oban
    # blocks (an umbrella, a host that also runs a second instance), another
    # block listing the same queue used to make the updater skip it here — the
    # missing-queue failure again, for a queue that is plainly absent from this
    # app.
    defp queue_configured?(content, app_name, queue) do
      Regex.match?(
        ~r/(?<![A-Za-z0-9_])#{Regex.escape(queue)}:\s*\S/,
        app_oban_block(content, app_name) || ConfigSplice.mask(content)
      )
    end

    # The body of `config :app_name, Oban, ...` (`ConfigSplice`'s span), comments
    # and string bodies blanked; nil when there is none.
    defp app_oban_block(content, app_name),
      do: ConfigSplice.block_code(content, app_name, strings: true)

    # An empty `queues: []` deliberately takes the manual path: Oban documents
    # an empty list as equivalent to `false` — "prevents any queues from
    # starting on init" — so a node that says it runs no queues should not
    # silently be given one (`allow_empty: false`).
    #
    # The splice itself — where the list opens and closes, nested lists, comments
    # and strings — is `ConfigSplice.append_to_list/5`; the queue goes after the
    # last real element, so a trailing `# comment` or a block of comment lines
    # at the end of the list cannot swallow the separating comma.
    defp insert_queue(content, app_name, queue, limit) do
      queue_atom = String.to_atom(queue)

      case append_entries(
             content,
             app_name,
             :queues,
             ["#{queue}: #{limit}"],
             &keyword_list_has_key?(&1, :queues, queue_atom, limit),
             allow_empty: false,
             fallback: fn -> queue_in_file_code?(content, queue) end
           ) do
        {:ok, result} ->
          if result != content,
            do: Mix.shell().info("  ✓ Found queues block, adding #{queue} queue")

          result

        {:error, why} ->
          queue_manual_notice(app_name, queue, limit, why)
          content
      end
    end

    # `queues: my_queues` — nothing can be checked inside it, so a queue named
    # in the file's code (not in a comment, a string or another app's block)
    # counts as configured, unverified.
    defp queue_in_file_code?(content, queue) do
      Regex.match?(
        ~r/(?<![A-Za-z0-9_])#{Regex.escape(queue)}:\s*\S/,
        ConfigSplice.file_code(content, strings: true)
      )
    end

    # The refusal when an edit would list something twice. The entry is usually
    # there already, under another spelling (an alias, Oban 2.24's new names, a
    # top-level `lifeline:`), so the step must not tell the host to add it.

    # Splice `entries` onto the end of `app_name`'s `key:` list and check the
    # result three times: with `verify` (`ConfigVerify.verify_or_rollback/3`) — the
    # file must still parse and the entries must be direct members of THAT list
    # — and with `ConfigSplice.preserves_original?/3`: apart from the entries,
    # the host's own config must parse to exactly what it did before. The
    # masking behind the splice is a heuristic, and a miss that put the comma
    # inside one of the host's strings still parses and still contains the
    # entries.
    #
    # `{:error, text}` carries a sentence for the operator saying why the
    # updater leaves the file alone. A list the host switched off (`false`,
    # `config :app, Oban, false`) is not a failure: one info line, the content
    # back unchanged, no manual step.
    @duplicate_text "the edit would have listed a plugin, crontab entry or queue twice — " <>
                      "it is probably already there under an alias or another name (Oban 2.24 renamed its plugins)"

    @doc false
    def append_entries(content, app_name, key, entries, verify, opts \\ []) do
      {fallback, opts} = Keyword.pop(opts, :fallback)

      case ConfigSplice.append_to_list(content, app_name, key, entries, opts) do
        {:ok, candidate} ->
          verify_candidate(content, candidate, entries, verify, app_name)

        {:error, reason} ->
          refused(content, key, reason, fallback)
      end
    end

    defp refused(content, key, reason, fallback) do
      why = ConfigSplice.reason_text(reason, key)

      cond do
        ConfigSplice.quiet?(reason) ->
          Mix.shell().info("  ℹ️  " <> why)
          {:ok, content}

        fallback && ConfigSplice.not_literal?(reason) && fallback.() ->
          Mix.shell().info("  ℹ️  Already configured (#{key} is not a literal list; not verified)")
          {:ok, content}

        true ->
          {:error, why}
      end
    end

    defp verify_candidate(content, candidate, entries, verify, app_name) do
      with {:ok, result} <- verified(content, candidate, verify),
           true <- ConfigSplice.preserves_original?(content, result, entries) do
        if ConfigSplice.introduces_duplicates?(content, result, app_name),
          do: {:error, @duplicate_text},
          else: {:ok, result}
      else
        _ ->
          {:error,
           "the edited file would not have parsed, would have changed something else in the " <>
             "config, or the entries would have landed in the wrong place"}
      end
    end

    defp verified(content, candidate, verify) do
      case ConfigVerify.verify_or_rollback(content, candidate, verify) do
        {:ok, result} -> {:ok, result}
        {:rolled_back, _original, _reason} -> :error
      end
    end

    defp queue_manual_notice(app_name, queue, limit, why) do
      manual_notice(
        "Could not add the #{queue} queue to the queues block for :#{app_name}: #{why}.",
        [add_line(why, "#{queue}: #{limit}")]
      )
    end

    # Every "could not edit your config" message goes through here: printed
    # now, and remembered so the update can repeat all of them in one block at
    # the end — a line in the middle of a long run is easy to scroll past, and
    # a host went a release without a cron entry that way.
    defp manual_notice(headline, lines) do
      Mix.shell().error("  ⚠️  " <> headline)
      Enum.each(lines, &Mix.shell().error("     " <> &1))
      record_manual_step(headline, lines)
    end

    @manual_steps_key {__MODULE__, :manual_steps}

    # Deduplicated: `phoenix_kit.update` runs the config pass twice when it has
    # to add the base configuration first, and a step must not be listed twice.
    defp record_manual_step(headline, lines) do
      step = {headline, lines}
      steps = Process.get(@manual_steps_key, [])
      unless step in steps, do: Process.put(@manual_steps_key, [step | steps])
      :ok
    end

    @doc """
    The manual steps the config editing of this run could not do itself, oldest
    first, as `{headline, lines}` — and forgets them. The update task prints
    them again as one closing block.
    """
    @spec take_manual_steps() :: [{String.t(), [String.t()]}]
    def take_manual_steps do
      steps = @manual_steps_key |> Process.get([]) |> Enum.reverse()
      Process.delete(@manual_steps_key)
      steps
    end

    @declined_key {__MODULE__, :declined}

    defp record_declined(names) do
      known = Process.get(@declined_key, [])
      Process.put(@declined_key, known ++ (names -- known))
      :ok
    end

    @doc """
    The entries this run left out because the host commented them out, in the
    order met — and forgets them. Shown by `manual_steps_summary/2`.
    """
    @spec take_declined() :: [String.t()]
    def take_declined do
      names = Process.get(@declined_key, [])
      Process.delete(@declined_key)
      names
    end

    @doc """
    The closing block for `take_manual_steps/0`'s result — printed LAST by the
    update, after the migration and asset output that would otherwise bury
    the one-line warnings. `""` when there is nothing to do by hand.

    The exit code stays 0 on purpose: the app boots and the schema is current;
    what is missing is a cron entry (a recovery sweep, a prune), i.e. a feature
    that is off, not a mismatch that breaks the host — unlike a pending
    migration, which does fail the task. A non-zero exit after a finished
    migration also makes a deploy script treat a completed update as failed.
    """
    @spec manual_steps_summary([{String.t(), [String.t()]}], [String.t()]) :: String.t()
    def manual_steps_summary(steps, declined \\ [])
    def manual_steps_summary([], []), do: ""

    def manual_steps_summary(steps, declined) do
      steps_block =
        if steps == [] do
          ""
        else
          body =
            steps
            |> Enum.with_index(1)
            |> Enum.map_join("\n", fn {{headline, lines}, n} ->
              "  #{n}. #{headline}\n" <> Enum.map_join(lines, "", &"       #{&1}\n")
            end)

          "\n⚠️  Manual steps needed — the update finished, but #{length(steps)} thing(s) in your " <>
            "config are left to you. Each says what to do; an entry that is missing means " <>
            "that feature stays off until it is added:\n\n" <>
            body
        end

      declined_block =
        if declined == [],
          do: "",
          else:
            "\nℹ️  Declined (commented out in your crontab), not added: #{Enum.join(declined, ", ")}\n"

      steps_block <> declined_block
    end

    @doc """
    How many manual steps have been recorded so far, without taking them — for
    a message that must not claim a clean update while some are pending.
    """
    @spec manual_step_count() :: non_neg_integer()
    def manual_step_count, do: @manual_steps_key |> Process.get([]) |> length()

    # True if `ast` has a `root_key: [...]` list containing `{key, value}` or
    # `{key, [limit: value]}` — the two shapes Oban accepts for a queue entry,
    # and the shared check behind confirming a splice into any flat
    # `key: value`-style keyword list (queues here) actually landed.
    defp keyword_list_has_key?(ast, root_key, key, value) do
      ConfigVerify.keyword_list_satisfies?(ast, root_key, fn list ->
        Enum.any?(list, fn
          {^key, ^value} ->
            true

          {^key, kw} when is_list(kw) ->
            ConfigVerify.keyword_get(kw, :limit) == {:ok, value}

          _ ->
            false
        end)
      end)
    end

    # Ensure Pruner has max_age configured for 30-day retention
    # I103: exposed (not `defp`) and `@doc false`, same reason as
    # `ensure_lifeline_plugin/2` above — a real unit-test seam for the
    # verify-and-rollback behavior against plain content strings, without an
    # Igniter/Rewrite context (this is only otherwise reachable through the
    # full `update_existing_oban_config/3` pipeline).
    @doc false
    def ensure_pruner_max_age(content, app_name) do
      # Scoped to THIS app's own `plugins:` list, and to its code: a Pruner in
      # another app's block, in a comment, or anywhere else in the file is not
      # this node's Pruner. The edit is made on the original text at the offsets
      # found on the masked copy, and only the first match is rewritten.
      case ConfigSplice.locate_list(content, app_name, :plugins) do
        {:ok, %{masked: masked, open: open, close: close}} ->
          inner = binary_part(masked, open + 1, close - open - 1)
          ensure_pruner_in(content, inner, open + 1)

        {:error, _reason} ->
          Mix.shell().info("  ℹ️  Pruner configuration not found or already has options")
          content
      end
    end

    @pruner_entry "{Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 30}"

    defp ensure_pruner_in(content, inner, offset) do
      cond do
        Regex.match?(~r/Oban\.Plugins\.Pruner[^{}]*max_age:/, inner) ->
          Mix.shell().info("  ℹ️  Pruner max_age already configured")
          content

        # A bare module — `Oban.Plugins.Pruner,` or one that ends the list,
        # on its own line or inside a one-line list. The rewrite never adds a
        # trailing comment: on a one-line list it would swallow the rest of
        # the line, and after a tuple it would swallow the comma.
        match =
            Regex.run(~r/(?<![{\w.])Oban\.Plugins\.Pruner(?=\s*(?:,|\z))/, inner, return: :index) ->
          Mix.shell().info("  ➕ Adding max_age to Oban.Plugins.Pruner...")
          apply_pruner_edit(content, offset, match)

        match = Regex.run(~r/\{Oban\.Plugins\.Pruner\}/, inner, return: :index) ->
          Mix.shell().info("  ➕ Adding max_age to {Oban.Plugins.Pruner}...")
          apply_pruner_edit(content, offset, match)

        true ->
          Mix.shell().info("  ℹ️  Pruner configuration not found or already has options")
          content
      end
    end

    defp apply_pruner_edit(content, offset, [{at, len}]) do
      start = offset + at

      candidate =
        binary_part(content, 0, start) <>
          @pruner_entry <> binary_part(content, start + len, byte_size(content) - start - len)

      apply_pruner_max_age(content, candidate)
    end

    defp apply_pruner_max_age(content, candidate) do
      case ConfigVerify.verify_or_rollback(content, candidate, &pruner_has_max_age?/1) do
        {:ok, result} ->
          result

        {:rolled_back, original, _reason} ->
          pruner_manual_notice()
          original
      end
    end

    defp pruner_manual_notice do
      manual_notice(
        "Could not safely add max_age to Oban.Plugins.Pruner " <>
          "(the insertion would have produced invalid or misplaced config).",
        ["Please set it manually: {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 30}"]
      )
    end

    defp pruner_has_max_age?(ast) do
      ConfigVerify.ast_contains?(ast, fn node ->
        case ConfigVerify.tuple_elements(node) do
          nil ->
            false

          elements ->
            Enum.any?(elements, &ConfigVerify.alias_matches?(&1, Oban.Plugins.Pruner)) and
              Enum.any?(elements, fn
                kw when is_list(kw) -> match?({:ok, _}, ConfigVerify.keyword_get(kw, :max_age))
                _ -> false
              end)
        end
      end)
    end

    @doc """
    Ensure the Lifeline plugin exists in an existing `config :app, Oban`
    block's `plugins:` list, adding it if missing.

    Rescues a job orphaned in `:executing` by a hard crash (BEAM `kill -9`,
    OOM, node failure) back to `:available` so it runs again — without it,
    an orphaned job sits stuck in `:executing` forever. That's more than a
    stalled retry: for a unique worker whose unique `states:` includes
    `:executing` (a self-scheduling chain deduping against its own
    in-flight run is a common pattern — see `phoenix_kit_emails`' pollers),
    an orphan permanently blocks every future insert for that worker too,
    not just the one crashed job.

    `rescue_after` is Oban's default of 60 minutes rather than anything
    more aggressive, and it must stay above the host's longest-running
    job. Lifeline rescues purely by elapsed time — it never checks whether
    the node is still alive — so a job that legitimately runs past
    `rescue_after` is flipped back to `:available` (or `:discarded`, if its
    attempts are exhausted) while the original process is still working,
    and re-executes concurrently. The longest worker timeout a PhoenixKit
    package declares is 50 minutes (`phoenix_kit_seo`'s sitemap build); workers with no
    `timeout/1` callback have no bound at all, which is the case the margin
    is really protecting.

    Public (not `defp`, unlike the sibling `ensure_*_queue/2` helpers)
    specifically so this can be unit-tested directly against plain content
    strings, the same way `oban_block_missing_prefix?/1` is — no live
    Igniter/Mix context needed.
    """
    @spec ensure_lifeline_plugin(String.t(), atom() | String.t()) :: String.t()
    def ensure_lifeline_plugin(content, app_name) do
      cond do
        lifeline_present?(content, app_name) ->
          maybe_raise_lifeline_rescue_after(content)

        # `lifeline: false` is the host's own refusal, like `plugins: false`.
        ConfigSplice.option_off?(content, app_name, :lifeline) ->
          Mix.shell().info(
            "  ℹ️  Oban lifeline is switched off in config (`lifeline: false`) — not added"
          )

          content

        true ->
          add_lifeline_plugin(content, app_name)
      end
    end

    defp add_lifeline_plugin(content, app_name) do
      Mix.shell().info("  ➕ Adding Oban.Plugins.Lifeline to Oban configuration...")

      # The list is spliced by `ConfigSplice.append_to_list/5` (nested lists
      # such as the Cron plugin's own `crontab: [...]` are skipped by bracket
      # depth, not by a lazy match to the first `]`), and bounded to THIS
      # app's own `config :app_name, Oban` block: a host with any OTHER
      # `plugins: [...]` list earlier in config.exs once got Lifeline put in
      # the wrong application's list, with a reported success.
      case append_entries(
             content,
             app_name,
             :plugins,
             [lifeline_entry()],
             &plugins_contains_module?(&1, app_name, Oban.Plugins.Lifeline)
           ) do
        {:ok, result} ->
          if result != content,
            do: Mix.shell().info("  ✓ Found plugins block, adding Lifeline plugin")

          result

        {:error, why} ->
          lifeline_manual_notice(app_name, why)
          content
      end
    end

    # By the tree and Oban's own naming — `{Oban.Lifeline, …}`, a top-level
    # `lifeline:`, an aliased `{Lifeline, …}` all count; adding another makes Oban
    # refuse to start ("found duplicate plugins"). A config the tree cannot read
    # falls back to the text.
    defp lifeline_present?(content, app_name) do
      case ConfigSplice.known_services(content, app_name) do
        {services, unknown?} ->
          Oban.Lifeline in services or
            (unknown? and Regex.match?(~r/Oban\.(?:Plugins\.)?Lifeline/, content))

        :error ->
          Regex.match?(~r/Oban\.(?:Plugins\.)?Lifeline/, content)
      end
    end

    defp lifeline_manual_notice(app_name, why) do
      manual_notice(
        "Could not add Lifeline to the plugins block for :#{app_name}: #{why}.",
        [add_line(why, lifeline_entry())]
      )
    end

    # True if `ast` has a `plugins: [...]` list containing a tuple naming
    # `module`, INSIDE `app_name`'s own `config :app_name, Oban` block —
    # shared by every splice below that adds a plugin tuple to an Oban
    # `plugins:` list. Scoped to `app_name` for the same reason the splices
    # themselves are: an unscoped `keyword_list_satisfies?/3` is satisfied by
    # ANY `plugins:` list in the file, including a different application's,
    # and would report success on an insertion that landed in the wrong
    # place — or never landed at all.
    defp plugins_contains_module?(ast, app_name, module) do
      ConfigVerify.app_config_satisfies?(ast, app_name, Oban, :plugins, fn list ->
        Enum.any?(list, &ConfigVerify.tuple_names_module?(&1, module))
      end)
    end

    # Single source for the entry every emit site writes, so the value and the
    # invariant behind it can't drift apart across the template, the backfill and
    # the manual-fallback message.
    defp lifeline_entry do
      "{Oban.Plugins.Lifeline, rescue_after: :timer.minutes(#{@lifeline_rescue_after_minutes})}"
    end

    # A Lifeline entry that is already present may still carry an unsafe
    # rescue_after — hosts that hand-wrote one, or copied Oban's own docs example
    # (`rescue_after: :timer.minutes(5)`), sit exactly in the window where a
    # long-running job is rescued mid-flight and executes twice. Presence alone is
    # not the thing worth checking, so raise a too-low literal instead of no-oping.
    #
    # Only the `:timer.minutes(N)` literal form is rewritten — the shape both
    # PhoenixKit and Oban's docs emit. Any other expression (raw milliseconds, a
    # module attribute, a runtime lookup) is left alone with a notice, because
    # rewriting it blind is how an installer corrupts a host's config.
    defp maybe_raise_lifeline_rescue_after(content) do
      pattern =
        ~r/\{Oban\.Plugins\.Lifeline,\s*rescue_after:\s*:timer\.minutes\((\d+)\)\}/

      case Regex.run(pattern, content, capture: :all) do
        [full_match, minutes] ->
          if String.to_integer(minutes) <= @lifeline_min_rescue_after_minutes do
            Mix.shell().info(
              "  ⬆️  Raising Lifeline rescue_after #{minutes} → #{@lifeline_rescue_after_minutes} minutes " <>
                "(at or below PhoenixKit's longest worker timeout, jobs would be rescued mid-flight)"
            )

            candidate = String.replace(content, full_match, lifeline_entry(), global: false)

            case ConfigVerify.verify_or_rollback(
                   content,
                   candidate,
                   &lifeline_rescue_after_raised?/1
                 ) do
              {:ok, result} ->
                result

              {:rolled_back, original, _reason} ->
                manual_notice(
                  "Could not safely raise Lifeline rescue_after " <>
                    "(the replacement would have produced invalid or misplaced config).",
                  ["Please set it manually: #{lifeline_entry()}"]
                )

                original
            end
          else
            Mix.shell().info("  ℹ️  Lifeline plugin already configured")
            content
          end

        nil ->
          Mix.shell().info("  ℹ️  Lifeline plugin already configured")
          content
      end
    end

    defp lifeline_rescue_after_raised?(ast) do
      ConfigVerify.ast_contains?(ast, fn node ->
        case ConfigVerify.tuple_elements(node) do
          nil -> false
          elements -> lifeline_tuple_raised?(elements)
        end
      end)
    end

    defp lifeline_tuple_raised?(elements) do
      Enum.any?(elements, &ConfigVerify.alias_matches?(&1, Oban.Plugins.Lifeline)) and
        Enum.any?(elements, &rescue_after_raised?/1)
    end

    # `:timer.minutes(N)` calls the ERLANG `:timer` module — a lowercase
    # atom, not an Elixir alias — so its AST head is a bare `:timer` atom,
    # never `{:__aliases__, _, [:timer]}` (that shape is for a capitalized
    # Elixir module reference).
    defp rescue_after_raised?(kw) when is_list(kw) do
      case ConfigVerify.keyword_get(kw, :rescue_after) do
        {:ok, {{:., _, [:timer, :minutes]}, _, [minutes]}} ->
          minutes == @lifeline_rescue_after_minutes

        _ ->
          false
      end
    end

    defp rescue_after_raised?(_), do: false

    # Any module path ending in the old worker's name. The replacement used to
    # be the literal "PhoenixKit.Posts.Workers.PublishScheduledPostsJob", a
    # module that exists in no repo — the real one is
    # `PhoenixKitPosts.Workers.PublishScheduledPostsJob`. So the Case 1 guard
    # matched, `String.replace/3` found nothing, and the branch returned the
    # content untouched while printing "🔄 Replacing…". Being `cond`'s first
    # clause, it also shadowed Cases 2-4, so the core worker was never added
    # either: an upgrading host kept the old posts worker, gained nothing, and
    # was told the opposite. That is why hosts are found running both cron
    # entries, which is what makes the posts sweep race itself on a single node.
    @old_posts_worker ~r/[A-Za-z0-9_.]*\bPublishScheduledPostsJob\b/
    @new_worker "PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker"

    @doc """
    Ensures the crontab schedules `ProcessScheduledJobsWorker`.

    Public for the same reason as `ensure_worker_cron_entries/2`: so it can be
    unit-tested directly against content strings.
    """
    @spec ensure_cron_plugin(String.t(), atom() | String.t()) :: String.t()
    def ensure_cron_plugin(content, app_name) do
      # Every check is scoped to `app_name`'s own Oban block (and the worker
      # check to its `crontab:` list): a mention in another app's block, or in
      # a comment elsewhere in the file, says nothing about this crontab. A
      # worker that appears only in a comment inside the list is a declined
      # entry — see `ensure_worker_cron_entries/2`.
      worker = crontab_state(content, app_name, {:module, @new_worker})
      block = ConfigSplice.block_code(content, app_name, strings: true) || ""
      old_worker? = Regex.match?(@old_posts_worker, block)

      cron_plugin? = cron_plugin?(content, app_name, block)

      if worker == :declined, do: note_declined([@new_worker])

      cond do
        # Case 1: the old worker is scheduled and the core worker is not.
        # Rename it in place — the core worker's catch-up already calls
        # PhoenixKitPosts.process_scheduled_posts/0, so it subsumes the entry.
        #
        # I103: deliberately NOT wrapped in `ConfigVerify.verify_or_rollback/3`,
        # unlike every other splice in this module — a plain identifier-to-
        # identifier text substitution cannot land on the wrong bracket or
        # misplace anything structurally, so there is no failure mode for a
        # parse-then-verify step to catch. `global: false` is left off (the
        # default, global replace) on purpose too: if the old module path
        # somehow appears more than once, renaming every occurrence
        # consistently is correct, not a hazard to guard against.
        old_worker? and worker == :missing ->
          Mix.shell().info(
            "  🔄 Replacing PublishScheduledPostsJob with ProcessScheduledJobsWorker..."
          )

          ConfigSplice.update_block(content, app_name, &rename_old_worker/1)

        # Case 1b: both are scheduled. Rewriting the old entry would leave two
        # identical crontab lines, so say what is there and change nothing —
        # the two are independently cronned callers of the same sweep, and
        # which one to drop is the host's decision, not ours.
        old_worker? and worker in [:active, :unverified] ->
          manual_notice(
            "Both PublishScheduledPostsJob and ProcessScheduledJobsWorker are in the crontab.",
            [
              "They run the same posts sweep from different queues, so scheduled posts can be",
              "published twice. Remove the PublishScheduledPostsJob entry — the core worker",
              "already covers it via catchup_scheduled_posts/0."
            ]
          )

          content

        # `cron: false` and no Cron anywhere else: the host switched cron off.
        # Like `plugins: false`, that is a choice, not a gap.
        cron_switched_off?(content, app_name, cron_plugin?, worker) ->
          Mix.shell().info("  ℹ️  Oban cron is switched off in config (`cron: false`) — not added")
          content

        # Case 2: the core worker is already scheduled — by the Cron plugin, or
        # (a host on Oban Pro) by another plugin's crontab; adding it to the
        # Cron plugin as well would run it twice.
        worker != :missing ->
          report_scheduled(worker, content)

        # Case 3: Cron plugin exists but no scheduled jobs worker - add new worker
        cron_plugin? ->
          Mix.shell().info(
            "  ➕ Adding ProcessScheduledJobsWorker to existing cron configuration..."
          )

          add_scheduled_posts_job_to_crontab(content, app_name)

        # Case 4: No cron plugin at all - add entire plugin with new worker
        true ->
          Mix.shell().info("  ➕ Adding Oban.Plugins.Cron with ProcessScheduledJobsWorker...")
          add_cron_plugin_to_plugins(content, app_name)
      end
    end

    # By the tree, so `alias Oban.Plugins.Cron` + `{Cron, …}` is a Cron plugin
    # too — adding a second one makes Oban refuse to start. A `plugins:` the tree
    # cannot read (a variable, a file that does not parse) falls back to the text.
    defp cron_plugin?(content, app_name, block) do
      # A crontab to write into exists — an empty legacy `crontab: []` too:
      # filling it makes it the Cron plugin, adding a plugin as well would list
      # Cron twice.
      if match?({:ok, _}, ConfigSplice.locate_list(content, app_name, :crontab)),
        do: true,
        else: cron_in_services?(content, app_name, block)
    end

    defp cron_in_services?(content, app_name, block) do
      case ConfigSplice.known_services(content, app_name) do
        {services, unknown?} -> Oban.Cron in services or (unknown? and cron_in_text?(block))
        :error -> cron_in_text?(block)
      end
    end

    # A commented-out worker was announced above ("left out"): no second line.
    defp report_scheduled(:declined, content), do: content

    defp report_scheduled(:unverified, content) do
      note_unverified([@new_worker])
      content
    end

    defp report_scheduled(_active, content) do
      Mix.shell().info("  ℹ️  Cron plugin and ProcessScheduledJobsWorker already configured")
      content
    end

    defp cron_switched_off?(content, app_name, cron_plugin?, worker),
      do:
        not cron_plugin? and worker == :missing and
          ConfigSplice.option_off?(content, app_name, :cron)

    defp cron_in_text?(block),
      do: String.contains?(block, "Oban.Plugins.Cron") or String.contains?(block, "Oban.Cron")

    # The rename touches code only: the same words in a comment stay as written.
    defp rename_old_worker(block) do
      code = ConfigSplice.mask(block, strings: true)

      @old_posts_worker
      |> Regex.scan(code, return: :index)
      |> Enum.reverse()
      |> Enum.reduce(block, fn [{at, len} | _], acc ->
        binary_part(acc, 0, at) <>
          @new_worker <> binary_part(acc, at + len, byte_size(acc) - at - len)
      end)
    end

    # Add ProcessScheduledJobsWorker to existing crontab.
    #
    # The splice is `ConfigSplice.append_to_list/5`, which appends after the
    # last real element of THIS app's `crontab:` list. Earlier versions of the
    # crontab splices (lazy `.*?`, then trim-and-look-for-a-comma) each failed on
    # a different ordinary shape: a `]` inside a comment, an element whose
    # `args:` is itself a list, a comment after the last tuple. The verify step
    # below stays as the net — it only accepts a result where the new tuple is a
    # direct member of the `crontab:` list itself.
    defp add_scheduled_posts_job_to_crontab(content, app_name) do
      entry = ~s({"* * * * *", #{@new_worker}})

      case append_entries(
             content,
             app_name,
             :crontab,
             [entry],
             &crontab_contains_module?(
               &1,
               app_name,
               PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker
             )
           ) do
        {:ok, result} ->
          result

        {:error, why} ->
          scheduled_posts_job_manual_notice(app_name, entry, why)
          content
      end
    end

    # True if `ast` has a `crontab: [...]` list containing a tuple naming
    # `module`, INSIDE `app_name`'s own `config :app_name, Oban` block — used
    # both to confirm a splice landed where it was meant to (a direct list
    # member, not nested inside some other entry's own value) and, unchanged,
    # to check the SAME thing for the sibling crontab-splice functions below.
    # Scoped to `app_name` for the same reason `plugins_contains_module?/3`
    # is: an unscoped check is satisfied by ANY `crontab:` list in the file.
    defp crontab_contains_module?(ast, app_name, module) do
      ConfigVerify.app_config_satisfies?(ast, app_name, Oban, :crontab, fn list ->
        Enum.any?(list, &ConfigVerify.tuple_names_module?(&1, module))
      end)
    end

    defp scheduled_posts_job_manual_notice(app_name, entry, why) do
      manual_notice(
        "Could not add ProcessScheduledJobsWorker to the crontab for :#{app_name}: #{why}.",
        [add_line(why, entry)]
      )
    end

    # The notification digest sweeps — one cron entry per cadence, matching the
    # generated template. `DigestWorker` is ONLY ever enqueued by these entries,
    # so a host missing them has silently-dead digest cadences: the creation path
    # already suppresses the per-event inbox row for a non-immediate cadence
    # (`Notifications.inapp_immediate?/2`), and with no cron there is no summary
    # to replace it — the user's notifications just vanish.
    @digest_cron_entries [
      {"0 * * * *", "hourly"},
      {"0 */12 * * *", "12h"},
      {"0 6 * * *", "daily"},
      {"0 6 * * 1", "weekly"}
    ]

    @doc """
    Ensures every notification digest cadence has a crontab entry.

    Runs AFTER `ensure_cron_plugin/2` (which guarantees a `crontab:` block
    exists) and is needed because that function short-circuits as soon as
    `ProcessScheduledJobsWorker` is present — so a host installed before the
    digest workers existed would keep a crontab without them forever, and
    `mix phoenix_kit.update` would never notice. Each cadence is checked
    independently, so a partially-updated crontab converges.

    Public (not `defp`, unlike the sibling `ensure_*_queue/2` helpers)
    specifically so this can be unit-tested directly against plain content
    strings, the same way `ensure_lifeline_plugin/2` is.
    """
    @spec ensure_digest_cron_entries(String.t(), atom() | String.t()) :: String.t()
    def ensure_digest_cron_entries(content, app_name) do
      {missing, declined, unverified} = split_digest_entries(content, app_name)
      note_declined(Enum.map(declined, &digest_name/1))
      note_unverified(Enum.map(unverified, &digest_name/1))

      if missing == [] do
        if declined == [] and unverified == [],
          do: Mix.shell().info("  ℹ️  notification digest cron entries already configured")

        content
      else
        Mix.shell().info("  ➕ Adding notification digest cron entries...")
        add_digest_entries_to_crontab(content, missing, app_name)
      end
    end

    # A cadence is "missing" only when this app's crontab neither schedules it
    # nor mentions it in a comment. One that is mentioned only in a comment
    # inside the list is DECLINED — the host commented the entry out on
    # purpose, and the updater does not put it back (see
    # `ensure_worker_cron_entries/2`).
    defp split_digest_entries(content, app_name) do
      Enum.reduce(@digest_cron_entries, {[], [], []}, fn {_cron, cadence} = entry,
                                                         {missing, declined, unverified} ->
        case crontab_state(content, app_name, {:digest, cadence}) do
          :active -> {missing, declined, unverified}
          :declined -> {missing, declined ++ [entry], unverified}
          :unverified -> {missing, declined, unverified ++ [entry]}
          :missing -> {missing ++ [entry], declined, unverified}
        end
      end)
    end

    # What this app's config says about a crontab entry:
    #
    #   * `:active` — a direct crontab entry schedules it in the app's Oban block
    #     (any `crontab:`: a `DynamicCron` list counts as scheduling it too, and
    #     adding it to the Cron plugin as well would run it twice);
    #   * `:declined` — it appears only in a comment inside the Cron plugin's list;
    #   * `:unverified` — the Cron plugin's list is not a literal one
    #     (`crontab: some_var`, `++`, `plugins: some_var`), nothing can be read
    #     inside it, but the entry is in the file's code (not a comment, a string
    #     or another app's block) — the variable is usually defined above the
    #     block;
    #   * `:missing` — none of those. Only this one earns a manual step: calling
    #     an unreadable list "missing" sent a host one step per entry, and
    #     following them would have scheduled everything twice.
    defp crontab_state(content, app_name, probe) do
      if scheduled_probe?(probe, content, app_name) do
        :active
      else
        case ConfigSplice.list_text(content, app_name, :crontab) do
          {:ok, %{original: original}} ->
            if probe_in_comment?(probe, original), do: :declined, else: :missing

          {:error, reason} ->
            if ConfigSplice.not_literal?(reason) and
                 (probe_in_block?(probe, content, app_name) or probe_in_file?(probe, content)),
               do: :unverified,
               else: :missing
        end
      end
    end

    defp probe_in_block?(probe, content, app_name) do
      case ConfigSplice.block_code(content, app_name, probe_mask(probe)) do
        nil -> false
        code -> probe_matches?(probe, code)
      end
    end

    # `alias PhoenixKit.Jobs.SweepWorker` + `{"*/5 * * * *", SweepWorker}` uses
    # the worker without ever spelling its full name.
    defp scheduled_probe?({:module, mod}, content, app_name),
      do: ConfigSplice.crontab_entry_used?(content, app_name, mod)

    defp scheduled_probe?({:digest, cadence}, content, app_name),
      do:
        ConfigSplice.crontab_entry_used?(
          content,
          app_name,
          "PhoenixKit.Notifications.DigestWorker",
          cadence
        )

    defp probe_in_file?(probe, content),
      do: probe_matches?(probe, ConfigSplice.file_code(content, probe_mask(probe)))

    # A module name is looked for with string bodies blanked (a name inside a
    # string is not an entry); the digest probe needs `cadence: "daily"`, which
    # is a string.
    defp probe_mask({:module, _}), do: [strings: true]
    defp probe_mask({:digest, _}), do: []

    # A module name is matched whole: `Mod.Workers.Sync` is not found inside
    # `Mod.Workers.SyncAll`, `Mod.Workers.Sync.Child` or `Other.Mod.Workers.Sync`
    # (module authors now choose the names, so one may be the prefix of another).
    defp probe_matches?({:module, mod}, code) do
      Regex.match?(~r/(?<![A-Za-z0-9_.])#{Regex.escape(mod)}(?![A-Za-z0-9_]|\.[A-Z])/, code)
    end

    # One tuple at a time: `[^{}]*` cannot cross a tuple's own braces, so
    # `cadence: "daily"` of one entry is never credited to another's
    # DigestWorker — and a worker reformatted over several lines still counts.
    defp probe_matches?({:digest, cadence}, code) do
      Regex.match?(~r/DigestWorker[^{}]*%\{[^{}]*cadence:\s*"#{Regex.escape(cadence)}"/, code)
    end

    # The same test on the list's comments alone (`#` markers kept, code blanked),
    # so an entry commented out over several lines reads the way it was written. The
    # updater's own notes about switched-off modules are not entries and are left out.
    defp probe_in_comment?(probe, original),
      do: probe_matches?(probe, original |> ConfigSplice.comments_only() |> drop_notes())

    # Blanks the lines that are such a note (`switched_off_comment/2`), whatever worker
    # it names.
    defp drop_notes(comments) do
      Regex.replace(
        Regex.compile!("^" <> switched_off_note("[^\\s{}]+") <> "$", "m"),
        comments,
        ""
      )
    end

    # `content` without the notes earlier runs left in this app's crontab about `workers`,
    # which are about to be added again: their entry was deleted by hand and the note was
    # not. The new entry brings its own, and the old one would sit above another entry.
    # Only whole lines of the updater's own shape naming one of those workers go.
    defp drop_stale_notes(content, app_name, workers) do
      case ConfigSplice.locate_list(content, app_name, :crontab) do
        {:ok, %{open: open, close: close}} ->
          list = binary_part(content, open + 1, close - open - 1)

          kept =
            Enum.reduce(workers, list, fn worker, acc ->
              note = switched_off_note(Regex.escape(worker))
              Regex.replace(Regex.compile!("(?<=\\n)" <> note <> "\\n"), acc, "")
            end)

          candidate =
            binary_part(content, 0, open + 1) <>
              kept <> binary_part(content, close, byte_size(content) - close)

          # Comments only: the file must read as it did.
          if ConfigSplice.preserves_original?(content, candidate, []),
            do: candidate,
            else: content

        {:error, _} ->
          content
      end
    end

    defp digest_name({_cron, cadence}),
      do: "PhoenixKit.Notifications.DigestWorker (#{cadence})"

    defp note_unverified([]), do: :ok

    defp note_unverified(names) do
      Mix.shell().info(
        "  ℹ️  Already configured (crontab is not a literal list; not verified): " <>
          Enum.join(names, ", ")
      )
    end

    defp note_declined([]), do: :ok

    defp note_declined(names) do
      Mix.shell().info(
        "  ℹ️  Left out because the crontab has them commented out (a declined entry): " <>
          Enum.join(names, ", ")
      )

      record_declined(names)
    end

    # Plain `{cron, Worker}` crontab entries that shipped after the first
    # installs. Same reasoning as the digest entries: `ensure_cron_plugin/2`
    # short-circuits once `ProcessScheduledJobsWorker` is present, so without an
    # explicit backfill a host that installed earlier never gains them.
    #
    # The prune workers among them delete nothing until an admin switches each one on
    # (`PhoenixKit.Settings.prune_enabled?/1`: `activity_prune_enabled`,
    # `notifications_prune_enabled`, `login_attempt_prune_enabled`,
    # `job_runs_prune_enabled`, `bucket_log_prune_enabled`, `trash_auto_empty_enabled`,
    # `api_approvals_prune_enabled`; all off by default), so backfilling them into an
    # existing host never starts deleting its data. Expiring tokens are not behind a
    # switch (Idempotency, OAuth, Handoff, Referrals, the codes of Confirm).
    @worker_cron_entries CoreCronWorkers.worker_cron_entries()

    # Entries the updater wrote that name a worker core no longer has. The console's
    # watchdog moved to `phoenix_kit_console` (`PhoenixKitConsole.Agent.WatchdogWorker`,
    # declared through its `oban_crons/0`, so `ensure_module_cron_entries/4` writes it
    # when the package is installed).
    @retired_cron_workers ["PhoenixKit.ConsoleAgent.WatchdogWorker"]

    @doc """
    Removes the crontab lines of workers core no longer ships
    (`PhoenixKit.ConsoleAgent.WatchdogWorker`, now in `phoenix_kit_console`).

    Removes a standalone entry line of the shape the updater wrote — either with
    a trailing comma (`{"<cron>", Worker},`) or as the last list entry without a
    trailing comma (`v3.13.0` appended `WatchdogWorker` last without one) — and
    only when the file still parses as Elixir afterwards (a line that is the body
    of an `if(..., do:)` would leave it broken). Anything else (a line holding
    other entries, an expression branch) is left as it is, named, and recorded
    as a manual step. Core keeps a no-op module under the old name until 4.0, so
    a line left in place does not stop Oban from starting.
    """
    @spec drop_retired_cron_entries(String.t(), atom() | String.t()) :: String.t()
    def drop_retired_cron_entries(content, _app_name) do
      Enum.reduce(@retired_cron_workers, content, fn worker, acc ->
        dropped = remove_retired_worker_lines(acc, worker)

        cond do
          dropped != acc and parses?(dropped) ->
            Mix.shell().info(
              "  ✅ Removed #{worker} from the crontab: it moved to phoenix_kit_console"
            )

            dropped

          Regex.match?(~r/^[^#\n]*\b#{Regex.escape(worker)}\b/m, acc) ->
            Mix.shell().info(
              "  ⚠️  Remove #{worker} from the crontab by hand: it moved to " <>
                "phoenix_kit_console (core's module of that name does nothing now)"
            )

            record_manual_step(
              "Remove #{worker} from the Oban crontab",
              [
                "It moved to phoenix_kit_console (core's module of that name does nothing now)."
              ]
            )

            acc

          true ->
            acc
        end
      end)
    end

    defp remove_retired_worker_lines(content, worker) do
      escaped = Regex.escape(worker)
      # Entry followed by a trailing comma (middle of list or trailing-comma style).
      with_comma = ~r/^[ \t]*\{"[^"\n]*",\s*#{escaped}\},[ \t]*(?:#[^\n]*)?\r?\n/m
      # Last entry without trailing comma, preceded by another element ending in `,`.
      last_after_comma =
        ~r/,([ \t]*(?:#[^\n]*)?\r?\n)[ \t]*\{"[^"\n]*",\s*#{escaped}\}[ \t]*(?:#[^\n]*)?\r?\n/m

      # Sole entry on its own line without a comma.
      sole_entry = ~r/^[ \t]*\{"[^"\n]*",\s*#{escaped}\}[ \t]*(?:#[^\n]*)?\r?\n/m

      with_comma
      |> Regex.replace(content, "")
      |> then(&Regex.replace(last_after_comma, &1, "\\1"))
      |> then(&Regex.replace(sole_entry, &1, ""))
    end

    defp parses?(content), do: match?({:ok, _}, Code.string_to_quoted(content))

    @doc """
    Every worker PhoenixKit itself expects in a host's crontab, by name: the scheduled-jobs
    sweep, the notification digests and the plain worker entries. For
    `mix phoenix_kit.doctor`, which compares them with the live crontab.
    """
    @spec required_kit_cron_workers() :: [String.t()]
    def required_kit_cron_workers,
      do: CoreCronWorkers.required_kit_cron_workers()

    @doc """
    Ensures the plain worker cron entries shipped since a host's install exist.

    Public for the same reason as `ensure_digest_cron_entries/2`: so it can be
    unit-tested directly against content strings.

    ## Declining an entry

    An entry that shows up in the crontab only inside a comment —
    `# {"30 4 * * *", PhoenixKit.Users.Referrals.PruneWorker}` — is **declined**:
    the updater leaves it out, says so, and never offers it again. Commenting
    the line out is what a host does anyway to switch an entry off while
    keeping a record of it, so the opt-out needs no new setting to learn; and a
    config key would have to be read from the very file being edited. The same
    applies to the digest entries. (A plain `contains?` has always behaved this
    way; it is now deliberate, announced, and written into the manual-step
    text.) Deleting the line is not a refusal — the updater cannot tell it
    from a crontab that predates the entry.
    """
    @spec ensure_worker_cron_entries(String.t(), atom() | String.t()) :: String.t()
    def ensure_worker_cron_entries(content, app_name) do
      ensure_cron_entries(content, app_name, @worker_cron_entries, "PhoenixKit worker")
    end

    @doc """
    Ensures the cron entries installed modules declare with
    `c:PhoenixKit.Module.oban_crons/0` (`PhoenixKit.ObanCrons`) exist in a host's crontab.

    Same rules as `ensure_worker_cron_entries/2`, which this shares its machinery with: an
    entry whose worker is already scheduled is left as it is (the host's schedule wins),
    one that is only commented out is declined and never offered again, a crontab that is
    not a literal list gets a manual step instead of an edit. Conflicting declarations are
    reported and the first one wins.

    An entry added while its module is switched off gets a comment line above it saying
    so and is named in the output (`PhoenixKit.ObanCrons`, "Entries of a switched-off module"); it
    is an active entry all the same.

    Public so it can be unit-tested against content strings; `declared` (a list of
    `{cron, worker_module}`) and `off` (`PhoenixKit.ObanCrons.switched_off/2`'s result;
    none when `declared` is given without it) are injectable for the same reason.
    """
    @spec ensure_module_cron_entries(
            String.t(),
            atom() | String.t(),
            [{String.t(), module()}] | nil,
            %{module() => [String.t()]} | nil
          ) :: String.t()
    def ensure_module_cron_entries(content, app_name, declared \\ nil, off \\ nil) do
      {declared, ask_off} = module_crons_to_write(declared, off)
      entries = Enum.map(declared, fn {cron, worker} -> {cron, inspect(worker)} end)
      workers = Map.new(declared, fn {_cron, worker} -> {inspect(worker), worker} end)

      ensure_cron_entries(content, app_name, entries, "module", fn missing ->
        marked = ask_off.(Enum.map(missing, fn {_cron, mod} -> workers[mod] end))

        for {_cron, mod} <- missing, names = marked[workers[mod]], into: %{}, do: {mod, names}
      end)
    end

    # The shared backfill: `entries` are `{cron, "Module.Name"}`; `label` names them in
    # the one line printed when something is added. `switched_off` is given the entries
    # about to be added and returns `%{"Module.Name" => module_names}` for those whose
    # modules are off.
    defp ensure_cron_entries(content, app_name, entries, label, switched_off \\ fn _ -> %{} end) do
      states =
        Enum.map(entries, fn {_cron, mod} = entry ->
          {entry, crontab_state(content, app_name, {:module, mod})}
        end)

      missing = for {entry, :missing} <- states, do: entry
      note_declined(for {{_cron, mod}, :declined} <- states, do: mod)
      note_unverified(for {{_cron, mod}, :unverified} <- states, do: mod)

      if missing == [] do
        content
      else
        Mix.shell().info("  ➕ Adding #{label} cron entries...")
        add_worker_entries_to_crontab(content, missing, app_name, switched_off.(missing))
      end
    end

    # Appended by `ConfigSplice.append_to_list/5` after the last real element of
    # THIS app's own `crontab:` — whatever follows it in the source (an
    # end-of-line comment, a block of comment lines, a missing or a trailing
    # comma) stays where it is. The earlier version trimmed the list body and
    # appended `",\n" <> entries`, which put the comma inside a trailing comment.
    defp add_worker_entries_to_crontab(content, missing, app_name, off) do
      entry = fn {cron, mod} -> ~s({"#{cron}", #{mod}}) end
      entries = Enum.map(missing, entry)

      comments =
        for {_cron, mod} = added <- missing, names = off[mod], into: %{} do
          {entry.(added), switched_off_comment(mod, names)}
        end

      base = drop_stale_notes(content, app_name, Enum.map(missing, fn {_cron, mod} -> mod end))

      case append_entries(
             base,
             app_name,
             :crontab,
             entries,
             &crontab_has_all_modules?(&1, app_name, missing),
             comments: comments
           ) do
        # Nothing was written (cron switched off, a list left alone).
        {:ok, ^base} ->
          content

        {:ok, result} ->
          note_switched_off(for {_cron, mod} <- missing, names = off[mod], do: {mod, names})
          result

        {:error, why} ->
          worker_entries_manual_notice(app_name, missing, why)
          content
      end
    end

    defp worker_entries_manual_notice(app_name, missing, why) do
      manual_notice(
        "Could not add worker cron entries for :#{app_name}: #{why}.",
        Enum.map(missing, fn {cron, mod} -> add_line(why, "{\"#{cron}\", #{mod}}") end) ++
          declining_hint(why)
      )
    end

    defp declining_hint(why) do
      if nested?(why) or duplicate?(why) or cron_nested?(why),
        do: [],
        else: [
          "To decline one instead, leave it in the crontab as a comment " <>
            "(# {\"…\", Module}) — a commented-out entry is not offered again."
        ]
    end

    # A block nested in an expression is not edited and not searched, so what
    # the host has there is unknown: the entries are listed as what to look for,
    # not as something to add.
    defp nested?(why), do: why == ConfigSplice.reason_text(:nested_block, :crontab)
    defp cron_nested?(why), do: why == ConfigSplice.reason_text(:cron_only_nested, :crontab)
    defp duplicate?(why), do: why == @duplicate_text

    defp add_line(why, text) do
      cond do
        nested?(why) -> "Expected there (check by hand): " <> text
        cron_nested?(why) -> "Entries for the nested block (check by hand): " <> text
        duplicate?(why) -> "Check whether it is already there (not added): " <> text
        true -> "Please manually add: " <> text
      end
    end

    # True if `ast` has a `crontab: [...]` list containing, for EVERY
    # `{_cron, mod_string}` pair in `missing`, a tuple naming that module —
    # scoped to `app_name`'s own Oban block for the same reason
    # `crontab_contains_module?/3` is.
    defp crontab_has_all_modules?(ast, app_name, missing) do
      ConfigVerify.app_config_satisfies?(ast, app_name, Oban, :crontab, fn list ->
        Enum.all?(missing, fn {_cron, mod} ->
          module = Module.concat(String.split(mod, "."))
          Enum.any?(list, &ConfigVerify.tuple_names_module?(&1, module))
        end)
      end)
    end

    # Append the missing digest entries to this app's crontab list — the same
    # splice, and the same reasons, as `add_worker_entries_to_crontab/3`.
    defp add_digest_entries_to_crontab(content, missing, app_name) do
      entries = Enum.map(missing, &digest_entry/1)

      case append_entries(
             content,
             app_name,
             :crontab,
             entries,
             &crontab_has_all_digest_cadences?(&1, app_name, missing)
           ) do
        {:ok, result} ->
          result

        {:error, why} ->
          digest_entries_manual_notice(app_name, entries, why)
          content
      end
    end

    defp digest_entry({cron, cadence}) do
      "{\"#{cron}\", PhoenixKit.Notifications.DigestWorker, args: %{cadence: \"#{cadence}\"}}"
    end

    defp digest_entries_manual_notice(app_name, entries, why) do
      manual_notice(
        "Could not add digest cron entries for :#{app_name}: #{why}.",
        Enum.map(entries, &add_line(why, &1)) ++ declining_hint(why)
      )
    end

    # True if `ast` has a `crontab: [...]` list containing, for EVERY
    # `{_cron, cadence}` in `missing`, a DigestWorker tuple whose `args:`
    # map carries that exact cadence — not just "a DigestWorker tuple
    # exists somewhere", which would pass even if only one of several
    # missing cadences actually landed.
    defp crontab_has_all_digest_cadences?(ast, app_name, missing) do
      ConfigVerify.app_config_satisfies?(ast, app_name, Oban, :crontab, fn list ->
        Enum.all?(missing, fn {_cron, cadence} ->
          Enum.any?(list, &digest_tuple_has_cadence?(&1, cadence))
        end)
      end)
    end

    defp digest_tuple_has_cadence?(node, cadence) do
      case ConfigVerify.tuple_elements(node) do
        nil ->
          false

        elements ->
          Enum.any?(
            elements,
            &ConfigVerify.alias_matches?(&1, PhoenixKit.Notifications.DigestWorker)
          ) and
            Enum.any?(elements, fn
              kw when is_list(kw) ->
                with {:ok, {:%{}, _meta, map_kv}} <- ConfigVerify.keyword_get(kw, :args),
                     {:ok, ^cadence} <- ConfigVerify.keyword_get(map_kv, :cadence) do
                  true
                else
                  _ -> false
                end

              _ ->
                false
            end)
      end
    end

    # Add Cron plugin to plugins list
    defp add_cron_plugin_to_plugins(content, app_name) do
      # Appended by `ConfigSplice.append_to_list/5` to THIS app's own `plugins:`
      # list — see `ensure_lifeline_plugin/2`. The entry's continuation lines
      # are indented relative to its first.
      entry =
        "{Oban.Plugins.Cron,\n" <>
          " crontab: [\n" <>
          "   {\"* * * * *\", PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker}\n" <>
          " ]}"

      case append_entries(
             content,
             app_name,
             :plugins,
             [entry],
             &crontab_contains_module?(
               &1,
               app_name,
               PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker
             )
           ) do
        {:ok, result} ->
          if result != content,
            do: Mix.shell().info("  ✓ Found plugins block, adding Cron plugin")

          result

        {:error, why} ->
          cron_plugin_manual_notice(app_name, why)
          content
      end
    end

    defp cron_plugin_manual_notice(app_name, why) do
      manual_notice(
        "Could not add Oban.Plugins.Cron to the plugins block for :#{app_name}: #{why}.",
        [add_line(why, "Oban.Plugins.Cron configuration")]
      )
    end

    # Get repo module from PhoenixKit config or detect from app
    defp get_repo_module(igniter) do
      config_path = "config/config.exs"
      app_name = IgniterHelpers.get_parent_app_name(igniter)

      if File.exists?(config_path) do
        content = File.read!(config_path)

        # First try: Look for existing PhoenixKit repo config
        case Regex.run(~r/config :phoenix_kit,\s+repo:\s+([A-Za-z0-9_.]+)/, content) do
          [_, repo] ->
            repo

          _ ->
            # Second try: Look for ecto_repos in app config
            app_module = Macro.camelize(to_string(app_name))

            case Regex.run(~r/config :#{app_name}.*?ecto_repos:\s*\[([A-Za-z0-9_.]+)\]/s, content) do
              [_, repo] -> repo
              _ -> "#{app_module}.Repo"
            end
        end
      else
        app_module = Macro.camelize(to_string(app_name))
        "#{app_module}.Repo"
      end
    rescue
      _ ->
        app_name = IgniterHelpers.get_parent_app_name(igniter)
        app_module = Macro.camelize(to_string(app_name))
        "#{app_module}.Repo"
    end

    # Check if Oban config already exists in the file
    defp oban_config_already_exists?(content, app_name) do
      lines = String.split(content, "\n")

      Enum.any?(lines, fn line ->
        trimmed = String.trim(line)

        # Not a comment and contains config for Oban
        # Also check for variations with spaces
        !String.starts_with?(trimmed, "#") and
          (String.contains?(line, "config :#{app_name}, Oban") or
             Regex.match?(~r/config\s+:#{app_name},\s+Oban/, line))
      end)
    end

    # Find the location to insert config before import_config statements
    defp find_import_config_location(content) do
      lines = String.split(content, "\n")

      # Look for import_config pattern
      import_index =
        Enum.find_index(lines, fn line ->
          trimmed = String.trim(line)
          String.starts_with?(trimmed, "import_config") or String.contains?(line, "import_config")
        end)

      case import_index do
        nil ->
          # No import_config found, append to end
          :append_to_end

        index ->
          # Find the start of the import_config block
          start_index = find_import_block_start(lines, index)

          # Split content at the start of import block
          before_lines = Enum.take(lines, start_index)
          after_lines = Enum.drop(lines, start_index)

          before_content = Enum.join(before_lines, "\n")
          after_content = Enum.join(after_lines, "\n")

          {:before_import, before_content, after_content}
      end
    end

    # Find the start of the import_config block (including preceding comments)
    defp find_import_block_start(lines, import_index) do
      lines
      |> Enum.take(import_index)
      |> Enum.reverse()
      |> Enum.reduce_while(import_index, fn line, current_index ->
        trimmed = String.trim(line)

        cond do
          # Comment line related to import
          String.starts_with?(trimmed, "#") and
              (String.contains?(line, "import") or String.contains?(line, "Import") or
                 String.contains?(line, "bottom") or String.contains?(line, "BOTTOM") or
                 String.contains?(line, "environment")) ->
            {:cont, current_index - 1}

          # Blank line
          trimmed == "" ->
            {:cont, current_index - 1}

          # config_env or similar
          String.contains?(line, "config_env()") or String.contains?(line, "env_config") ->
            {:cont, current_index - 1}

          # Stop at any other code
          true ->
            {:halt, current_index}
        end
      end)
    end

    # Add notice about Oban configuration
    @doc """
    Adds Oban to the parent application's supervision tree.

    This function ensures that Oban starts automatically when the application starts,
    with correct positioning in the supervisor tree:
    - AFTER PhoenixKit.Supervisor (PhoenixKit services available)
    - BEFORE Endpoint (Oban ready before HTTP requests)

    ## Important

    Oban MUST start AFTER PhoenixKit.Supervisor because PhoenixKit.Supervisor
    depends on Repo, and Oban also depends on Repo. The correct order is:
    1. Repo (database connection)
    2. PhoenixKit.Supervisor (uses Repo for Settings)
    3. Oban (uses Repo for job persistence)

    ## Parameters
    - `igniter` - The igniter context

    ## Returns
    Updated igniter with Oban added to application supervisor.
    """
    def add_oban_supervisor(igniter) do
      app_name = IgniterHelpers.get_parent_app_name(igniter)
      {igniter, endpoint} = Phoenix.select_endpoint(igniter)

      # Build AST for: Application.get_env(:app_name, Oban)
      # Using Sourceror to parse the code string into AST
      get_env_code = "Application.get_env(:#{app_name}, Oban)"
      get_env_ast = Sourceror.parse_string!(get_env_code)

      # Use Igniter API to add Oban with explicit positioning
      # Pass {Module, {:code, ast}} format so Igniter doesn't escape the AST
      # This ensures correct order: Repo → PhoenixKit → Oban → Endpoint
      igniter
      |> Application.add_new_child(
        {Oban, {:code, get_env_ast}},
        after: [PhoenixKit.Supervisor],
        before: [endpoint]
      )
    end

    @doc """
    Checks if Oban supervisor is configured in application.ex.

    ## Parameters
    - `igniter` - The igniter context for detecting parent app name

    ## Returns
    Boolean indicating if Oban supervisor exists in application.ex.
    """
    def oban_supervisor_exists?(igniter) do
      app_name = IgniterHelpers.get_parent_app_name(igniter)
      app_file = "lib/#{app_name}/application.ex"

      if File.exists?(app_file) do
        content = File.read!(app_file)

        # Check for Oban in children list
        String.contains?(content, "{Oban,") or
          String.contains?(content, "Application.get_env(:#{app_name}, Oban)")
      else
        false
      end
    rescue
      _ -> false
    end

    # The same queues the automatic path writes (core's and every installed module's),
    # two spaces deeper for the notice's indentation.
    defp manual_queue_lines do
      nil
      |> generated_queue_lines(nil)
      |> String.split("\n")
      |> Enum.map_join("\n", &("  " <> &1))
    end

    # Add notice when manual configuration is required
    defp add_manual_config_notice(igniter, repo_module) do
      app_name = IgniterHelpers.get_parent_app_name(igniter)

      notice = """
      ⚠️  Manual Configuration Required: Oban

      PhoenixKit couldn't automatically configure Oban for background jobs.

      Please add the following to config/config.exs:

        config :#{app_name}, Oban,
          repo: #{repo_module},
          queues: [
      #{manual_queue_lines()}
          ],
          plugins: [
            # Pruner: delete completed/discarded jobs after 30 days
            {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 30},
            # Lifeline: rescue jobs orphaned in :executing by a hard crash
            # (rescue_after must exceed your longest-running job)
            #{lifeline_entry()},
            {Oban.Plugins.Cron,
             crontab: [
               {"* * * * *", PhoenixKit.ScheduledJobs.Workers.ProcessScheduledJobsWorker},
               {"0 3 * * *", PhoenixKit.Modules.Storage.Workers.PruneTrashJob},
               {"0 4 * * *", PhoenixKit.Notifications.PruneWorker},
               {"10 4 * * *", PhoenixKit.Activity.PruneWorker},
               {"30 4 * * *", PhoenixKit.Users.Referrals.PruneWorker},
               {"45 4 * * *", PhoenixKit.Users.LoginAttemptsPruneWorker},
               {"*/5 * * * *", PhoenixKit.Jobs.SweepWorker},
               {"15 4 * * *", PhoenixKit.Jobs.PruneWorker},
               {"20 4 * * *", PhoenixKit.Modules.Storage.Workers.BucketLogPruneWorker},
               {"35 4 * * *", PhoenixKit.API.Idempotency.PruneWorker},
               {"*/5 * * * *", PhoenixKit.API.Confirm.ExpiryWorker},
               {"40 4 * * *", PhoenixKit.API.Confirm.PruneWorker},
               {"50 4 * * *", PhoenixKit.API.OAuth.PruneWorker},
               {"55 4 * * *", PhoenixKit.Handoff.PruneWorker},
               {"0 * * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "hourly"}},
               {"0 */12 * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "12h"}},
               {"0 6 * * *", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "daily"}},
               {"0 6 * * 1", PhoenixKit.Notifications.DigestWorker, args: %{cadence: "weekly"}}
             ]}
          ]

      And add the following to lib/#{app_name}/application.ex in the children list:

        {Oban, Application.get_env(:#{app_name}, Oban)}

      IMPORTANT: Restart your server after making these changes.

      Without this configuration, the storage system cannot process uploaded files,
      scheduled posts will not be published automatically, and sitemap generation
      will not work asynchronously.
      """

      Igniter.add_notice(igniter, notice)
    end
  end
end
