defmodule Mix.Tasks.PhoenixKit.Update.FloorAndDryRunTest do
  @moduledoc """
  The second pass of `mix phoenix_kit.update` (`full_update/2`) in the order
  that keeps a refused or previewed run from touching the host:

    * a database below this release's floor is refused BEFORE the Igniter
      pass (config.exs, application.ex, the root layout) and before the
      post-Igniter steps (CSS, vendored JS, migration files). The designer
      box's run at V220 edited config.exs and wrote 13 module migrations
      first, then stopped — and wrote a second set after the bridge.
    * `--dry-run` runs Igniter's preview and skips every step that writes
      outside Igniter.

  The JS splices that write the root layout and `app.js` straight to disk
  are checked against a real temp directory: under `--dry-run` they leave
  every file as it was.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.PhoenixKit.Update
  alias PhoenixKit.Install.IgniterHelpers
  alias PhoenixKit.Install.JsIntegration
  alias PhoenixKit.Migrations.Postgres, as: MigrationsPostgres

  setup do
    tmp_dir =
      Path.join(System.tmp_dir!(), "pk_update_floor_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf!(tmp_dir) end)
    {:ok, tmp_dir: tmp_dir}
  end

  # Each step reports itself; the Igniter and finish steps also write a file,
  # standing in for the writes the real ones make.
  defp steps(test_pid, tmp_dir, status) do
    %{
      start_app: fn -> send(test_pid, {:step, :start_app}) end,
      installation_status: fn prefix ->
        send(test_pid, {:step, {:status, prefix}})
        status
      end,
      igniter: fn ->
        send(test_pid, {:step, :igniter})
        File.write!(Path.join(tmp_dir, "config.exs"), "edited")
        :changes_made
      end,
      finish: fn _opts ->
        send(test_pid, {:step, :finish})
        File.write!(Path.join(tmp_dir, "module_migration.exs"), "written")
      end
    }
  end

  defp steps_run(acc \\ []) do
    receive do
      {:step, name} -> steps_run([name | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "below the floor" do
    test "raises after the database check and before anything is written", %{tmp_dir: tmp_dir} do
      floor = MigrationsPostgres.minimum_version()

      error =
        assert_raise Mix.Error, fn ->
          Update.full_update(
            [prefix: "public"],
            steps(self(), tmp_dir, {:current_version, floor - 1})
          )
        end

      assert error.message =~ "below this release's floor"
      assert error.message =~ MigrationsPostgres.bridge_version()
      assert error.message =~ "Nothing was changed."

      assert steps_run() == [:start_app, {:status, "public"}]
      assert File.ls!(tmp_dir) == []
    end

    # After the first pass wrote the missing configuration (Oban config, no
    # Oban supervisor child yet), a refusal in the second pass used to say
    # only what was written, not that the host is left half-updated.
    test "a refusal after the first pass says the update is not finished", %{tmp_dir: tmp_dir} do
      floor = MigrationsPostgres.minimum_version()
      Process.put(:phoenix_kit_retry_pass, true)

      error =
        try do
          assert_raise Mix.Error, fn ->
            Update.full_update(
              [prefix: "public"],
              steps(self(), tmp_dir, {:current_version, floor - 1})
            )
          end
        after
          Process.delete(:phoenix_kit_retry_pass)
        end

      assert error.message =~ "Only the missing configuration added above was written."
      assert error.message =~ "NOT finished"
      assert error.message =~ "Oban"
      assert error.message =~ "mix phoenix_kit.update"
      assert steps_run() == [:start_app, {:status, "public"}]
    end

    test "a dry run below the floor is refused the same way", %{tmp_dir: tmp_dir} do
      floor = MigrationsPostgres.minimum_version()

      assert_raise Mix.Error, ~r/below this release's floor/, fn ->
        Update.full_update(
          [prefix: "public", dry_run: true],
          steps(self(), tmp_dir, {:current_version, floor - 1})
        )
      end

      assert File.ls!(tmp_dir) == []
    end

    test "at the floor the update goes ahead", %{tmp_dir: tmp_dir} do
      floor = MigrationsPostgres.minimum_version()

      assert :changes_made ==
               Update.full_update(
                 [prefix: "public"],
                 steps(self(), tmp_dir, {:current_version, floor})
               )

      assert steps_run() == [:start_app, {:status, "public"}, :igniter, :finish]
    end

    test "a status other than a readable version is left to the Igniter pass",
         %{tmp_dir: tmp_dir} do
      for status <- [{:not_installed}, {:unknown_version}, {:unreachable, :econnrefused}] do
        Update.full_update([prefix: "public"], steps(self(), tmp_dir, status))
        assert [:start_app, _, :igniter, :finish] = steps_run()
      end
    end
  end

  describe "--prefix naming a schema with no installation" do
    test "another schema than the configured one is refused before anything is written",
         %{tmp_dir: tmp_dir} do
      error =
        assert_raise Mix.Error, fn ->
          Update.full_update([prefix: "typo"], steps(self(), tmp_dir, {:not_installed}))
        end

      assert error.message =~ ~s(in the "typo" schema)
      assert error.message =~ ~s(this project uses "public")
      assert error.message =~ "Nothing was changed."
      assert steps_run() == [:start_app, {:status, "typo"}]
      assert File.ls!(tmp_dir) == []
    end

    test "an installation there, or a database that cannot tell, goes on", %{tmp_dir: tmp_dir} do
      current = MigrationsPostgres.current_version()

      for status <- [{:current_version, current}, {:unknown_version}, {:unreachable, :closed}] do
        Update.full_update([prefix: "other"], steps(self(), tmp_dir, status))
        assert steps_run() == [:start_app, {:status, "other"}, :igniter, :finish]
      end
    end

    test "without the flag, or with the configured prefix, a fresh database goes on",
         %{tmp_dir: tmp_dir} do
      for opts <- [[], [prefix: "public"]] do
        Update.full_update(opts, steps(self(), tmp_dir, {:not_installed}))
        assert steps_run() == [:start_app, {:status, "public"}, :igniter, :finish]
      end
    end
  end

  describe "--no-start below the floor" do
    defp schema_only_steps(test_pid, status) do
      %{
        app_config: fn -> send(test_pid, {:step, :app_config}) end,
        installation_status: fn prefix ->
          send(test_pid, {:step, {:status, prefix}})
          status
        end,
        core_migration: fn status, prefix -> send(test_pid, {:step, {:core, status, prefix}}) end,
        gen_migration: fn args -> send(test_pid, {:step, {:gen_migration, args}}) end,
        migrate: fn -> send(test_pid, {:step, :migrate}) end,
        verify_core: fn prefix -> send(test_pid, {:step, {:verify_core, prefix}}) end
      }
    end

    # `phoenix_kit.gen.migration` reads the version off filenames, so it wrote
    # a step-up migration for a below-floor database, and ecto.migrate then
    # failed with a raw BelowFloorError instead of the bridge message.
    test "refuses with the bridge message before generating a migration" do
      floor = MigrationsPostgres.minimum_version()

      error =
        assert_raise Mix.Error, fn ->
          capture_io(fn ->
            Update.run_schema_only_update(
              [prefix: "public"],
              schema_only_steps(self(), {:current_version, floor - 1})
            )
          end)
        end

      assert error.message =~ "below this release's floor"
      assert error.message =~ MigrationsPostgres.bridge_version()
      assert error.message =~ "Nothing was changed."
      assert steps_run() == [:app_config, {:status, "public"}]
    end

    test "at the floor it writes the step-up from the database's version, migrates, re-reads" do
      floor = MigrationsPostgres.minimum_version()
      status = {:current_version, floor}

      capture_io(fn ->
        Update.run_schema_only_update([prefix: "public"], schema_only_steps(self(), status))
      end)

      assert steps_run() == [
               :app_config,
               {:status, "public"},
               {:core, status, "public"},
               :migrate,
               {:verify_core, "public"}
             ]
    end

    test "a version it cannot read falls back to the filename-based generator" do
      capture_io(fn ->
        Update.run_schema_only_update(
          [prefix: "public"],
          schema_only_steps(self(), {:unknown_version})
        )
      end)

      assert steps_run() == [
               :app_config,
               {:status, "public"},
               {:gen_migration, ["--prefix", "public"]},
               :migrate,
               {:verify_core, "public"}
             ]
    end

    # The filenames cannot stand in for a database that did not answer: an
    # install with only the installer's file reads as V1 and got a v1_to_vN
    # file whatever the database held.
    test "a database that does not answer stops the run before anything is written" do
      capture_io(fn ->
        assert_raise Mix.Error, ~r/could not be reached/, fn ->
          Update.run_schema_only_update(
            [prefix: "public"],
            schema_only_steps(self(), {:unreachable, :econnrefused})
          )
        end
      end)

      assert steps_run() == [:app_config, {:status, "public"}]
    end

    # `ecto.migrate` exits 0 having done nothing when the file sat where the
    # repo does not look; the run printed "Database schema is up to date".
    test "a database still behind after migrating fails the run, without the success line" do
      floor = MigrationsPostgres.minimum_version()
      behind = MigrationsPostgres.current_version() - 1

      steps =
        Map.put(schema_only_steps(self(), {:current_version, floor}), :verify_core, fn prefix ->
          Update.verify_core_migrated({:current_version, behind}, prefix)
        end)

      out =
        capture_io(fn ->
          assert_raise Mix.Error, ~r/was not verified/, fn ->
            Update.run_schema_only_update([prefix: "public"], steps)
          end
        end)

      refute out =~ "Database schema is up to date"
    end
  end

  describe "--dry-run" do
    test "runs Igniter's preview and none of the post-Igniter steps", %{tmp_dir: tmp_dir} do
      floor = MigrationsPostgres.minimum_version()
      steps = steps(self(), tmp_dir, {:current_version, floor})
      # The preview itself writes nothing; Igniter is responsible for that.
      test_pid = self()

      steps = %{
        steps
        | igniter: fn ->
            send(test_pid, {:step, :igniter})
            :dry_run_with_changes
          end
      }

      output =
        capture_io(fn ->
          assert :dry_run_with_changes ==
                   Update.full_update([prefix: "public", dry_run: true], steps)
        end)

      assert steps_run() == [:start_app, {:status, "public"}, :igniter]
      assert File.ls!(tmp_dir) == []
      assert output =~ "Dry run (--dry-run): nothing was written"
      assert output =~ "asset rebuild"
    end

    test "--skip-assets drops the asset line from the dry-run report" do
      steps = %{
        start_app: fn -> :ok end,
        installation_status: fn _ -> {:not_installed} end,
        igniter: fn -> :dry_run_with_no_changes end,
        finish: fn _ -> flunk("finish ran in a dry run") end
      }

      output =
        capture_io(fn ->
          Update.full_update([prefix: "public", dry_run: true, skip_assets: true], steps)
        end)

      refute output =~ "asset rebuild"
    end

    test "both option parsers declare the switch" do
      %Igniter.Mix.Task.Info{schema: schema} = Update.info(["--dry-run"], nil)
      assert schema[:dry_run] == :boolean

      source = File.read!("lib/mix/tasks/phoenix_kit.update.ex")

      [_, switches_block] =
        Regex.run(~r/OptionParser\.parse\(argv,\s*switches:\s*\[(.*?)\]\s*,\s*aliases/s, source)

      assert switches_block =~ "dry_run: :boolean"
    end

    test "--help documents it" do
      assert capture_io(fn -> Update.run(["--help"]) end) =~ "--dry-run"
    end
  end

  describe "JS splices that write to disk directly" do
    @layout "lib/phoenix_kit_web/components/layouts/root.html.heex"

    @layout_content """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <title>Probe</title>
        <script defer phx-track-static type="text/javascript" src={~p"/assets/js/app.js"}></script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """

    @app_js """
    const liveSocket = new LiveSocket("/live", Socket, {
      hooks: {...colocatedHooks},
    })
    """

    defp probe_project(tmp_dir) do
      File.mkdir_p!(Path.join(tmp_dir, Path.dirname(@layout)))
      File.write!(Path.join(tmp_dir, @layout), @layout_content)
      File.mkdir_p!(Path.join(tmp_dir, "assets/js"))
      File.write!(Path.join(tmp_dir, "assets/js/app.js"), @app_js)
    end

    defp run_splices(argv) do
      igniter = %{Igniter.new() | args: %Igniter.Mix.Task.Args{argv: argv}}

      igniter
      |> JsIntegration.ensure_module_js_integration()
      |> JsIntegration.ensure_theme_bootstrap()
    end

    test "--dry-run leaves the layout and app.js untouched and seeds nothing",
         %{tmp_dir: tmp_dir} do
      probe_project(tmp_dir)

      igniter = File.cd!(tmp_dir, fn -> run_splices(["--dry-run"]) end)

      assert File.read!(Path.join(tmp_dir, @layout)) == @layout_content
      assert File.read!(Path.join(tmp_dir, "assets/js/app.js")) == @app_js
      refute File.exists?(Path.join(tmp_dir, "priv/static/assets/vendor/phoenix_kit_modules.js"))

      assert Enum.any?(
               igniter.notices,
               &(&1 =~ "Dry run: would add the PhoenixKit theme bootstrap")
             )

      assert Enum.any?(igniter.notices, &(&1 =~ "Dry run: would add the module-hooks script tag"))
    end

    test "without --dry-run the same splices do write (the test reaches the write path)",
         %{tmp_dir: tmp_dir} do
      probe_project(tmp_dir)

      igniter = File.cd!(tmp_dir, fn -> run_splices([]) end)

      layout = File.read!(Path.join(tmp_dir, @layout))
      assert layout =~ "ThemeBootstrap.theme_bootstrap"
      assert layout =~ "phoenix_kit_modules.js"
      assert File.exists?(Path.join(tmp_dir, "priv/static/assets/vendor/phoenix_kit_modules.js"))

      # The notice names the marker that keeps the bootstrap out for good.
      added = Enum.find(igniter.notices, &(&1 =~ "Added the PhoenixKit theme bootstrap"))
      assert added =~ JsIntegration.host_managed_marker()

      # ...and the marker does what the notice says.
      with_marker =
        String.replace(
          @layout_content,
          "<title>",
          JsIntegration.host_managed_marker() <> "\n<title>"
        )

      assert JsIntegration.theme_bootstrap_plan(with_marker) == :host_managed
    end

    # The first pass (config.exs missing Ueberauth/Hammer/Oban) runs before
    # the app starts, so the floor cannot be checked yet. It used to run the
    # whole Igniter pipeline, writing the layout and app.js straight to disk
    # (and staging mix.exs/application.ex edits) before the second pass
    # refused a below-floor database with "Only the missing configuration
    # added above was written."
    test "the missing-config first pass writes the configuration and nothing else",
         %{tmp_dir: tmp_dir} do
      probe_project(tmp_dir)

      File.write!(Path.join(tmp_dir, "mix.exs"), """
      defmodule Probe.MixProject do
        use Mix.Project
        def project, do: [app: :probe, version: "0.1.0"]
      end
      """)

      File.mkdir_p!(Path.join(tmp_dir, "config"))
      File.write!(Path.join(tmp_dir, "config/config.exs"), "import Config\n")

      Process.put(:phoenix_kit_config_status, :missing)

      igniter =
        try do
          File.cd!(tmp_dir, fn ->
            Update.igniter(%{Igniter.new() | args: %Igniter.Mix.Task.Args{argv: []}})
          end)
        after
          Process.delete(:phoenix_kit_config_status)
        end

      assert File.read!(Path.join(tmp_dir, @layout)) == @layout_content
      assert File.read!(Path.join(tmp_dir, "assets/js/app.js")) == @app_js
      refute File.exists?(Path.join(tmp_dir, "priv/static/assets/vendor/phoenix_kit_modules.js"))

      # Igniter's buffer: config.exs is written (created here), no other file.
      edited =
        igniter.rewrite
        |> Rewrite.sources()
        |> Enum.filter(
          &(Rewrite.Source.updated?(&1) or not File.exists?(Path.join(tmp_dir, &1.path)))
        )
        |> Enum.map(& &1.path)

      assert "config/config.exs" in edited
      assert Enum.all?(edited, &String.starts_with?(&1, "config/")), inspect(edited)

      config =
        igniter.rewrite |> Rewrite.source!("config/config.exs") |> Rewrite.Source.get(:content)

      assert config =~ "Hammer"
    end

    test "dry_run?/1 reads the flag from argv or options" do
      assert IgniterHelpers.dry_run?(%{
               Igniter.new()
               | args: %Igniter.Mix.Task.Args{argv: ["--dry-run"]}
             })

      assert IgniterHelpers.dry_run?(%{
               Igniter.new()
               | args: %Igniter.Mix.Task.Args{options: [dry_run: true]}
             })

      refute IgniterHelpers.dry_run?(Igniter.new())
    end
  end
end
