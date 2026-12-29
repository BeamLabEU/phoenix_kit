defmodule PhoenixKit.Install.FreshInstallTest do
  @moduledoc """
  `PhoenixKit.Install.FreshInstall`: whether `mix phoenix_kit.install` runs on
  a new installation, and the new-install-only steps that depend on it. A
  re-run over an existing site wrote `trusted_proxies: []` (Enter at the proxy
  question behind nginx: every visitor 127.0.0.1) and `hide_disabled_routes:
  true` into a site that never had them.
  """
  use ExUnit.Case, async: true

  import Igniter.Test

  alias Mix.Tasks.PhoenixKit.Install
  alias PhoenixKit.Install.FreshInstall
  alias PhoenixKit.Install.InstallDefaults
  alias PhoenixKit.Install.MigrationStrategy
  alias PhoenixKit.ObanSchema

  @config "import Config\n"

  setup do
    InstallDefaults.forget_answers()
    on_exit(&InstallDefaults.forget_answers/0)
    :ok
  end

  defp status(answer), do: [installation_status: fn "public" -> answer end]

  defp project(files \\ %{}, app_name \\ :my_app) do
    test_project(app_name: app_name, files: Map.put_new(files, "config/config.exs", @config))
  end

  defp fresh?(igniter, opts) do
    {_igniter, fresh?} = FreshInstall.decide(igniter, "public", opts)
    fresh?
  end

  defp config(igniter) do
    igniter.rewrite |> Rewrite.source!("config/config.exs") |> Rewrite.Source.get(:content)
  end

  describe "decide/3" do
    test "no PhoenixKit migration and a database without PhoenixKit: new" do
      assert fresh?(project(), status({:not_installed}))
    end

    test "a database that cannot be read leaves it to the files" do
      assert fresh?(project(), status({:unreachable, :econnrefused}))

      raising = [installation_status: fn _ -> raise "connection refused" end]
      assert fresh?(project(), raising)

      exiting = [installation_status: fn _ -> exit(:noproc) end]
      assert fresh?(project(), exiting)
    end

    test "a squashed host (no PhoenixKit file, the database has it) is existing" do
      refute fresh?(project(), status({:current_version, 230}))
      refute fresh?(project(), status({:unknown_version}))
    end

    test "a PhoenixKit migration in priv/repo/migrations is existing" do
      files = %{"priv/repo/migrations/20260101000000_add_phoenix_kit_tables.exs" => "# m\n"}
      refute fresh?(project(files), status({:not_installed}))
    end

    test "a PhoenixKit migration in another repo's priv/<repo>/migrations is existing" do
      files = %{
        "priv/app_repo/migrations/20260101000000_phoenix_kit_update_v230_to_v240.exs" => "# m\n"
      }

      refute fresh?(project(files), status({:not_installed}))
    end

    test "a PhoenixKit migration under a configured repo's own :priv is existing" do
      app = :"fresh_install_custom_priv_#{System.unique_integer([:positive])}"
      repo = Module.concat([Macro.camelize(to_string(app)), "Repo"])
      Application.put_env(app, :ecto_repos, [repo])
      Application.put_env(app, repo, priv: "db/main")

      on_exit(fn ->
        Application.delete_env(app, :ecto_repos)
        Application.delete_env(app, repo)
      end)

      files = %{"db/main/migrations/20260101000000_add_phoenix_kit_tables.exs" => "# m\n"}
      refute fresh?(project(files, app), status({:not_installed}))
    end

    test "the database is not asked when a file already decides" do
      files = %{"priv/repo/migrations/20260101000000_add_phoenix_kit_tables.exs" => "# m\n"}
      asked = [installation_status: fn _ -> flunk("asked the database") end]
      refute fresh?(project(files), asked)
    end

    test "a host's own migrations do not count" do
      files = %{"priv/repo/migrations/20260101000000_create_products.exs" => "# m\n"}
      assert fresh?(project(files), status({:not_installed}))
    end

    test "assign/3 keeps the answer for fetch/1" do
      igniter = FreshInstall.assign(project(), "public", status({:current_version, 230}))
      assert {_igniter, false} = FreshInstall.fetch(igniter)
    end
  end

  test "a squashed installation never gets another initial migration" do
    igniter =
      project()
      |> FreshInstall.assign("public", status({:current_version, 230}))
      |> MigrationStrategy.create_phoenix_kit_migration_only([])

    refute igniter.assigns[:phoenix_kit_new_install?]
    assert igniter.notices != [] or igniter.warnings != []

    refute Enum.any?(Rewrite.sources(igniter.rewrite), fn source ->
             String.ends_with?(Rewrite.Source.get(source, :path), "_add_phoenix_kit_tables.exs")
           end)
  end

  # So that `mix phoenix_kit.update` writes no Oban step for a project that
  # never had an older schema.
  test "a new installation's migration notes the Oban schema it leaves" do
    igniter =
      project()
      |> FreshInstall.assign("public", status({:not_installed}))
      |> MigrationStrategy.create_phoenix_kit_migration_only([])

    source =
      igniter.rewrite
      |> Rewrite.sources()
      |> Enum.find(
        &String.ends_with?(Rewrite.Source.get(&1, :path), "_add_phoenix_kit_tables.exs")
      )

    note = ObanSchema.install_note("public", ObanSchema.installed_version())
    assert Rewrite.Source.get(source, :content) =~ note
  end

  describe "the installer's new-install-only defaults" do
    test "a new installation gets them" do
      igniter =
        project()
        |> FreshInstall.assign("public", status({:not_installed}))
        |> Install.new_install_defaults(trusted_proxy: ["10.0.0.0/8"])

      config = config(igniter)
      assert config =~ "hide_disabled_routes: true"
      assert config =~ ~s|trusted_proxies: ["10.0.0.0/8"]|
      assert config =~ ~s|project_title: "My App"|
    end

    test "a re-run over an existing installation writes none of them, and asks nothing" do
      igniter =
        project()
        |> FreshInstall.assign("public", status({:current_version, 230}))
        |> Install.new_install_defaults([])

      config = config(igniter)
      refute config =~ "hide_disabled_routes"
      refute config =~ "trusted_proxies"
      refute config =~ "project_title"
      assert Enum.any?(igniter.notices, &(&1 =~ "Existing PhoenixKit installation"))
    end

    test "an explicit --trusted-proxy is still written on an existing installation" do
      igniter =
        project()
        |> FreshInstall.assign("public", status({:current_version, 230}))
        |> Install.new_install_defaults(trusted_proxy: ["127.0.0.1/8"])

      config = config(igniter)
      assert config =~ ~s|trusted_proxies: ["127.0.0.1/8"]|
      refute config =~ "hide_disabled_routes"
    end

    test "the pipeline decides before any step writes" do
      source = File.read!("lib/mix/tasks/phoenix_kit.install.ex")
      [_, rest] = String.split(source, "defp install_pipeline(igniter) do", parts: 2)
      [pipeline, _] = String.split(rest, "IgniterHelpers.tidy_messages()", parts: 2)
      [first_step | _] = Regex.run(~r/\|> ([A-Za-z.]+)/, pipeline, capture: :all_but_first)
      assert first_step == "FreshInstall.assign"
      refute pipeline =~ ~r/\|> InstallDefaults\.add_/
      refute pipeline =~ ~r/\|> BasicConfiguration\.add_new_app_defaults/
    end
  end
end
