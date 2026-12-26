# Igniter-only helper: every caller is a `mix phoenix_kit.*` igniter task,
# which is itself guarded the same way. Igniter is an OPTIONAL dependency
# (see mix.exs), so a host that scopes it to `only: [:dev, :test]` compiles
# :prod without it — unguarded, this module emitted
# "Igniter.X is undefined" warnings on every production build.
if Code.ensure_loaded?(Igniter) do
  defmodule PhoenixKit.Install.MailerConfig do
    @moduledoc """
    Handles mailer configuration for PhoenixKit installation.

    This module provides functionality to:
    - Configure development mailer with Swoosh.Adapters.Local
    - Add production mailer templates for various providers
    - Generate appropriate notices for mailer setup
    """
    use PhoenixKit.Install.IgniterCompat

    alias Igniter.Project.Config
    alias PhoenixKit.Install.FinchSetup
    alias PhoenixKit.Install.IgniterHelpers
    alias PhoenixKit.Install.RuntimeDetector

    # :dev-guarded Local adapter, inserted AFTER `import Config`. Never at
    # line 1 — that is a CompileError (`undefined function config/3`).
    @runtime_dev_mailer """
    # PhoenixKit mailer configuration
    if config_env() == :dev do
      config :phoenix_kit, PhoenixKit.Mailer,
        adapter: Swoosh.Adapters.Local
    end
    """

    @doc """
    Adds PhoenixKit mailer configuration for development and production.

    Now supports both delegation mode and built-in mode:
    - **Delegation mode**: Configure PhoenixKit to use parent app's mailer
    - **Built-in mode**: Configure PhoenixKit's own mailer (legacy)

    ## Parameters
    - `igniter` - The igniter context

    ## Returns
    Updated igniter with mailer configuration and notices.
    """
    def add_mailer_configuration(igniter) do
      igniter
      |> repair_runtime_import_order()
      |> add_mailer_delegation_config()
      |> add_prod_mailer_config()
      |> FinchSetup.add_finch_configuration()
      |> add_mailer_production_notice()
    end

    @doc """
    Relocates any `config` calls that sit above `import Config` in
    `config/runtime.exs`.

    The 2.13.6 installer could write the Local mailer adapter at line 1,
    which is a CompileError (`undefined function config/3`) on the next
    boot. Safe to run on update as well as install: idempotent, no-op
    when the file is already well-formed or missing.
    """
    def repair_runtime_import_order(igniter) do
      if Igniter.exists?(igniter, "config/runtime.exs") do
        Igniter.update_file(igniter, "config/runtime.exs", fn source ->
          content = Rewrite.Source.get(source, :content)

          updated =
            content
            |> RuntimeDetector.ensure_import_config_first()
            |> RuntimeDetector.wrap_unguarded_local_mailer()

          if updated == content do
            source
          else
            Rewrite.Source.update(source, :content, updated)
          end
        end)
      else
        igniter
      end
    rescue
      _ ->
        igniter
    end

    # Add mailer delegation configuration - detects and uses parent app's mailer
    defp add_mailer_delegation_config(igniter) do
      parent_app_name = IgniterHelpers.get_parent_app_name(igniter)

      case detect_parent_mailer(parent_app_name) do
        {:ok, parent_mailer} ->
          # Configure PhoenixKit to use parent app's mailer
          Config.configure_new(
            igniter,
            "config.exs",
            :phoenix_kit,
            [:mailer],
            parent_mailer
          )

        :not_found ->
          # Fall back to built-in PhoenixKit mailer
          add_dev_mailer_config(igniter)
      end
    end

    # Add Local mailer adapter for development - supports both dev.exs and runtime.exs
    defp add_dev_mailer_config(igniter) do
      # Read through the Igniter project, not the disk: a test project, a
      # --dry-run and an earlier step of the same run all see the files as the
      # project holds them.
      {igniter, runtime} = project_content(igniter, "config/runtime.exs")
      {igniter, dev} = project_content(igniter, "config/dev.exs")

      case RuntimeDetector.detect_config_pattern(runtime, dev) do
        :runtime ->
          insert_into_runtime_file(igniter)

        :dev_exs ->
          add_simple_dev_mailer_config(igniter)

        :config_exs ->
          add_config_exs_mailer_config(igniter)
      end
    end

    # Simple dev.exs configuration (legacy behavior)
    defp add_simple_dev_mailer_config(igniter) do
      Config.configure_new(
        igniter,
        "dev.exs",
        :phoenix_kit,
        [PhoenixKit.Mailer],
        adapter: Swoosh.Adapters.Local
      )
    end

    # Add mailer config to config.exs with environment check
    defp add_config_exs_mailer_config(igniter) do
      config_content = """
      # PhoenixKit mailer configuration
      if config_env() == :dev do
        config :phoenix_kit, PhoenixKit.Mailer,
          adapter: Swoosh.Adapters.Local
      end
      """

      # Try to append to config.exs, fall back to notice if it fails
      try do
        Igniter.update_file(igniter, "config/config.exs", fn source ->
          current_content = Rewrite.Source.get(source, :content)

          # A re-run must not append a second copy of the block.
          if String.contains?(current_content, "# PhoenixKit mailer configuration") do
            source
          else
            updated_content = current_content <> "\n" <> config_content
            Rewrite.Source.update(source, :content, updated_content)
          end
        end)
      rescue
        _ ->
          add_runtime_config_notice(igniter)
      end
    end

    defp insert_into_runtime_file(igniter) do
      Igniter.update_file(igniter, "config/runtime.exs", fn source ->
        original = Rewrite.Source.get(source, :content)

        repaired =
          original
          |> RuntimeDetector.ensure_import_config_first()
          |> RuntimeDetector.wrap_unguarded_local_mailer()

        updated =
          if String.contains?(repaired, "config :phoenix_kit, PhoenixKit.Mailer") do
            repaired
          else
            RuntimeDetector.insert_after_import_config(repaired, @runtime_dev_mailer)
          end

        if updated == original do
          source
        else
          Rewrite.Source.update(source, :content, updated)
        end
      end)
    rescue
      e ->
        IO.warn("Failed to automatically configure runtime.exs: #{inspect(e)}")
        add_runtime_config_notice(igniter)
    end

    defp project_content(igniter, path) do
      if Igniter.exists?(igniter, path) do
        igniter = Igniter.include_existing_file(igniter, path)

        case Rewrite.source(igniter.rewrite, path) do
          {:ok, source} -> {igniter, Rewrite.Source.get(source, :content)}
          _ -> {igniter, nil}
        end
      else
        {igniter, nil}
      end
    end

    # Detect parent application's mailer module
    defp detect_parent_mailer(app_name) do
      app_module = app_name |> to_string() |> Macro.camelize()

      # Common mailer module patterns
      mailer_candidates = [
        Module.concat([app_module, "Mailer"]),
        Module.concat([app_module <> "Web", "Mailer"])
      ]

      # Find the first existing mailer module
      mailer_candidates
      |> Enum.find(&mailer_module_exists?/1)
      |> case do
        nil -> :not_found
        mailer -> {:ok, mailer}
      end
    end

    # Check if a mailer module exists in the project
    defp mailer_module_exists?(module) do
      case Code.ensure_compiled(module) do
        {:module, _} -> function_exported?(module, :deliver, 1)
        _ -> false
      end
    rescue
      _ -> false
    end

    # Add production mailer configuration template as comments
    defp add_prod_mailer_config(igniter) do
      prod_config_template = get_prod_mailer_template()

      try do
        if Igniter.exists?(igniter, "config/prod.exs") do
          # Try Igniter first for better integration
          Igniter.update_file(igniter, "config/prod.exs", fn source ->
            try do
              current_content = Rewrite.Source.get(source, :content)

              # Only add template if PhoenixKit mailer config doesn't already exist
              if String.contains?(current_content, "# Configure PhoenixKit mailer for production") do
                # Config already exists, no changes needed
                source
              else
                # Add the template
                updated_content = current_content <> "\n" <> prod_config_template
                Rewrite.Source.update(source, :content, updated_content)
              end
            rescue
              _ ->
                # Fallback: just return original source if there's an error
                source
            end
          end)
        else
          # Create prod.exs with import Config and template. Through Igniter
          # only, so --dry-run writes nothing and the path is the project's.
          initial_content = "import Config\n" <> prod_config_template
          Igniter.create_new_file(igniter, "config/prod.exs", initial_content)
        end
      rescue
        e ->
          IO.warn("Failed to add production mailer config: #{inspect(e)}")
          igniter
      end
    end

    # Production mailer pointer, appended to config/prod.exs once. The first
    # line is the marker `add_prod_mailer_config/1` checks before adding it, so
    # keep it first and unchanged. The how-to itself lives in the guide, which
    # stays current; a copy pasted into every host's prod.exs did not.
    @doc false
    def get_prod_mailer_template do
      """
      # Configure PhoenixKit mailer for production
      #
      # Outgoing mail goes through the integration chosen in the admin panel
      # (Settings -> Emails Transactional -> Default Integration: Amazon SES,
      # SMTP or Brevo), or else through your app's own mailer
      # (config :phoenix_kit, mailer: MyApp.Mailer). Set the sender on the
      # Sender Identity tab. Step by step, Amazon SES included:
      # https://hexdocs.pm/phoenix_kit/aws-email-setup.html
      """
    end

    # Add brief notice about mailer configuration
    defp add_mailer_production_notice(igniter) do
      parent_app_name = IgniterHelpers.get_parent_app_name(igniter)

      notice =
        case detect_parent_mailer(parent_app_name) do
          {:ok, parent_mailer} ->
            "📧 Email configured to use #{inspect(parent_mailer)} (see config/prod.exs for production setup)"

          :not_found ->
            "📧 Email configured (built-in PhoenixKit.Mailer, see config/prod.exs)"
        end

      Igniter.add_notice(igniter, notice)
    end

    # Add notice when runtime configuration cannot be automatically applied
    defp add_runtime_config_notice(igniter) do
      notice = """
      ⚠️  Manual Configuration Required

      PhoenixKit couldn't automatically configure the mailer due to complex config patterns.

      Please add the following configuration manually:

      Option 1: Add to config/runtime.exs (in the dev block, before any import_config):

        if config_env() == :dev do
          config :phoenix_kit, PhoenixKit.Mailer,
            adapter: Swoosh.Adapters.Local
        end

      Option 2: Add to config/dev.exs:

        config :phoenix_kit, PhoenixKit.Mailer,
          adapter: Swoosh.Adapters.Local

      After adding the configuration, run: mix deps.get
      """

      Igniter.add_notice(igniter, notice)
    end
  end
end
