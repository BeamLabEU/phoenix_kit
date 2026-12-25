defmodule PhoenixKit.GeneralReviewUnitsTest do
  @moduledoc """
  Database-free fixes from the 2026-12-25 general review.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Migrations.Postgres.Helpers
  alias PhoenixKitWeb.Live.Settings.Crawlers
  alias PhoenixKitWeb.Live.Settings.Organization

  describe "validate_prefix!/1" do
    test "refuses a prefix with a trailing newline" do
      # `$` matches before a final newline, so "auth\n" used to pass and then
      # match nothing in the catalogue lookups.
      for bad <- ["auth\n", "public\n", "\nauth"] do
        assert_raise ArgumentError, ~r/invalid PhoenixKit schema prefix/, fn ->
          Helpers.validate_prefix!(bad)
        end
      end
    end
  end

  describe "Organization.normalize_tax_rate/1" do
    test "a blank rate is no tax" do
      assert Organization.normalize_tax_rate("") == {:ok, "0"}
      assert Organization.normalize_tax_rate("  ") == {:ok, "0"}
      assert Organization.normalize_tax_rate(nil) == {:ok, "0"}
    end

    test "a number from 0 to 100 is kept as typed" do
      assert Organization.normalize_tax_rate(" 20 ") == {:ok, "20"}
      assert Organization.normalize_tax_rate("7.5") == {:ok, "7.5"}
      assert Organization.normalize_tax_rate("100") == {:ok, "100"}
    end

    test "anything else is refused" do
      for bad <- ["abc", "-1", "100.01", "1e2", "20%", "1,5", %{}] do
        assert Organization.normalize_tax_rate(bad) == :error, inspect(bad)
      end
    end
  end

  describe "Crawlers.robots_txt_path/1" do
    test "falls back to the project-relative path without a host application" do
      assert Crawlers.robots_txt_path(nil) == Path.join(["priv", "static", "robots.txt"])

      assert Crawlers.robots_txt_path(:no_such_application_here) ==
               Path.join(["priv", "static", "robots.txt"])
    end

    test "uses the host application's own priv when the file is there" do
      # An application whose priv/static holds a robots.txt is found by its
      # application directory, whatever the working directory is.
      app = :phoenix_kit
      path = Application.app_dir(app, "priv/static/robots.txt")

      if File.exists?(path) do
        assert Crawlers.robots_txt_path(app) == path
      else
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, "User-agent: *\n")
        on_exit(fn -> File.rm(path) end)
        assert Crawlers.robots_txt_path(app) == path
      end
    end
  end
end
