defmodule PhoenixKit.Install.PrefixConfigTest do
  # async: false — mutates the :phoenix_kit application env.
  use ExUnit.Case, async: false

  import Igniter.Test

  alias PhoenixKit.Install.PrefixConfig

  setup do
    original = Application.get_env(:phoenix_kit, :prefix)

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:phoenix_kit, :prefix)
        value -> Application.put_env(:phoenix_kit, :prefix, value)
      end
    end)

    :ok
  end

  describe "resolve_prefix/1" do
    test "explicit --prefix option wins" do
      Application.put_env(:phoenix_kit, :prefix, "from_config")
      assert PrefixConfig.resolve_prefix(prefix: "from_flag") == "from_flag"
    end

    test "falls back to config :phoenix_kit, :prefix" do
      Application.put_env(:phoenix_kit, :prefix, "companyplexus")
      assert PrefixConfig.resolve_prefix([]) == "companyplexus"
    end

    test "defaults to public when neither is set" do
      Application.delete_env(:phoenix_kit, :prefix)
      assert PrefixConfig.resolve_prefix([]) == "public"
    end

    test "ignores blank or non-binary config values" do
      Application.put_env(:phoenix_kit, :prefix, "")
      assert PrefixConfig.resolve_prefix([]) == "public"

      Application.put_env(:phoenix_kit, :prefix, :auth)
      assert PrefixConfig.resolve_prefix([]) == "public"
    end

    test "raises on an invalid explicit --prefix instead of passing it through" do
      # Regression: --prefix "" / quoting-requiring values used to flow
      # into tooling SQL and the generated migration, failing only at
      # mix ecto.migrate time.
      for bad <- ["", "My-App", "sp ace", "1abc"] do
        assert_raise ArgumentError, ~r/invalid PhoenixKit schema prefix/, fn ->
          PrefixConfig.resolve_prefix(prefix: bad)
        end
      end
    end

    test "raises on an invalid configured prefix" do
      Application.put_env(:phoenix_kit, :prefix, "Bad-Prefix")

      assert_raise ArgumentError, ~r/invalid PhoenixKit schema prefix/, fn ->
        PrefixConfig.resolve_prefix([])
      end
    end
  end

  describe "add_prefix_configuration/2" do
    test "an explicit prefix replaces one already in config" do
      igniter =
        test_project(
          files: %{
            "config/config.exs" => "import Config\nconfig :phoenix_kit, prefix: \"old_schema\"\n",
            "config/test.exs" => "import Config\nconfig :phoenix_kit, prefix: \"old_schema\"\n"
          }
        )
        |> PrefixConfig.add_prefix_configuration("new_schema")
        |> apply_igniter!()

      for file <- ["config/config.exs", "config/test.exs"] do
        content = igniter.rewrite |> Rewrite.source!(file) |> Rewrite.Source.get(:content)
        assert content =~ ~s(prefix: "new_schema")
        refute content =~ "old_schema"
      end
    end

    test "an explicit public prefix replaces another schema in config" do
      # The run migrates into public (the flag wins for it); a config left at the
      # other schema would send every later command there.
      Application.put_env(:phoenix_kit, :prefix, "old_schema")

      igniter =
        test_project(
          files: %{
            "config/config.exs" => "import Config\nconfig :phoenix_kit, prefix: \"old_schema\"\n",
            "config/test.exs" => "import Config\nconfig :phoenix_kit, prefix: \"old_schema\"\n"
          }
        )
        |> PrefixConfig.add_prefix_configuration("public")
        |> apply_igniter!()

      for file <- ["config/config.exs", "config/test.exs"] do
        content = igniter.rewrite |> Rewrite.source!(file) |> Rewrite.Source.get(:content)
        assert content =~ ~s(prefix: "public")
        refute content =~ "old_schema"
      end
    end

    test "public writes nothing when the config names no other schema, nor does no flag" do
      Application.delete_env(:phoenix_kit, :prefix)
      files = %{"config/config.exs" => "import Config\n"}

      for prefix <- ["public", nil] do
        igniter =
          test_project(files: files)
          |> PrefixConfig.add_prefix_configuration(prefix)
          |> apply_igniter!()

        content =
          igniter.rewrite |> Rewrite.source!("config/config.exs") |> Rewrite.Source.get(:content)

        refute content =~ "prefix:"
      end

      Application.put_env(:phoenix_kit, :prefix, "old_schema")
      igniter = test_project(files: files) |> PrefixConfig.add_prefix_configuration(nil)
      assert igniter.notices == []
    end
  end
end
