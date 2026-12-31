defmodule PhoenixKitWeb.Components.Core.NumberFormatterTest do
  @moduledoc """
  Both formats guarded on `is_integer/1`, so a float fell through to
  `to_string/1` — `1234.5` rendered as `"1234.5"`, ungrouped, from a component
  whose entire job is grouping.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias PhoenixKitWeb.Components.Core.NumberFormatter

  defp render_number(assigns) do
    render_component(&NumberFormatter.formatted_number/1, assigns)
  end

  describe "a float with no decimals" do
    test "renders the rounded whole number, grouped" do
      # `float_to_binary(decimals: 0)` has no decimal point to split on.
      html = render_number(%{number: 1234.5, decimals: 0})

      assert html =~ "1,235"
      refute html =~ "1,235."
    end
  end

  describe "integers" do
    test "group with commas" do
      assert render_number(%{number: 1_234_567}) =~ "1,234,567"
    end

    test "a negative number keeps its sign in the right place" do
      # Grouping "-1234" from the right would produce "-,123,4".
      assert render_number(%{number: -1234}) =~ "-1,234"
    end

    test "short form abbreviates" do
      assert render_number(%{number: 1_234_567, format: :short}) =~ "1.2M"
    end

    test "zero renders as zero" do
      assert render_number(%{number: 0}) =~ ">0<"
    end
  end

  describe "floats" do
    test "with decimals, the whole part groups and the fraction is kept" do
      assert render_number(%{number: 1234.5, decimals: 2}) =~ "1,234.50"
    end

    test "rounds to the requested precision" do
      assert render_number(%{number: 1234.567, decimals: 1}) =~ "1,234.6"
    end

    test "a negative float keeps its sign" do
      assert render_number(%{number: -1234.5, decimals: 1}) =~ "-1,234.5"
    end

    test "short form still abbreviates" do
      assert render_number(%{number: 1_234_567.89, decimals: 1, format: :short}) =~ "1.2M"
    end

    test "WITHOUT decimals, output is unchanged from before" do
      # Grouping floats by default would silently change what every existing
      # float caller renders — a behaviour change, not a fix. Opt-in only.
      assert render_number(%{number: 1234.5}) =~ "1234.5"
    end
  end

  describe "locale" do
    @nbsp "\u00A0"

    test "groups and marks decimals the language's way" do
      assert render_number(%{number: 1_234_567, locale: "et"}) =~ "1#{@nbsp}234#{@nbsp}567"
      assert render_number(%{number: 1234.5, decimals: 2, locale: "de"}) =~ "1.234,50"
      assert render_number(%{number: 1234.5, decimals: 2, locale: "en"}) =~ "1,234.50"
    end

    test "groups a float even without decimals" do
      assert render_number(%{number: 1234.5, locale: "ru"}) =~ "1#{@nbsp}234,5"
    end

    test "short form abbreviates Decimal values too" do
      assert render_number(%{number: Decimal.new(1_500_000), format: :short, locale: "de"}) =~
               "1,5M"
    end

    test ":short takes the decimal mark" do
      assert render_number(%{number: 1_234_567, format: :short, locale: "et"}) =~ "1,2M"
      assert render_number(%{number: 1_234_567, format: :short, locale: "en"}) =~ "1.2M"
    end

    test ":short rounds a float to decimals first, as without a locale" do
      assert render_number(%{number: 999.99, format: :short, decimals: 0}) =~ "1.0K"
      assert render_number(%{number: 999.99, format: :short, decimals: 0, locale: "en"}) =~ "1.0K"
    end

    test ":short steps up instead of printing scientific notation" do
      # `"#{1000.0}"` is `"1.0e3"`, so 999_950 used to render as "1.0e3K".
      assert render_number(%{number: 999_950, format: :short}) =~ "1.0M"
      refute render_number(%{number: 999_950, format: :short}) =~ "e3"
      assert render_number(%{number: 999_949, format: :short}) =~ "999.9K"
      assert render_number(%{number: 999_950, format: :short, locale: "de"}) =~ "1,0M"
      assert render_number(%{number: 999_950_000_000, format: :short}) =~ "1000.0B"
    end

    test ":short below 1000 keeps the decimals it was given" do
      assert render_number(%{number: 4.7, format: :short, decimals: 1}) =~ "4.7"
      assert render_number(%{number: 4.7, format: :short, decimals: 1, locale: "de"}) =~ "4,7"
      assert render_number(%{number: -4.7, format: :short, decimals: 1, locale: "de"}) =~ "-4,7"

      assert render_number(%{
               number: Decimal.new("4.7"),
               format: :short,
               decimals: 1,
               locale: "de"
             }) =~ "4,7"

      assert render_number(%{number: 999.99, format: :short, decimals: 0}) =~ "1.0K"
    end

    test ":short below the first abbreviation keeps the fraction" do
      # Without a locale the path writes the number as it is; truncating the
      # localized one rendered 4.7 as "4" and 999.95 as "999".
      assert render_number(%{number: 4.7, format: :short}) =~ "4.7"
      assert render_number(%{number: 4.7, format: :short, locale: "en"}) =~ "4.7"
      assert render_number(%{number: 4.7, format: :short, locale: "de"}) =~ "4,7"
      assert render_number(%{number: -4.7, format: :short, locale: "de"}) =~ "-4,7"

      assert render_number(%{number: Decimal.new("999.95"), format: :short, locale: "de"}) =~
               "999,95"

      # 1000 and over still abbreviates, as it did.
      assert render_number(%{number: 1234.5, format: :short, locale: "de"}) =~ "1,2K"
    end

    test ":current reads the page's language" do
      Gettext.with_locale(PhoenixKitWeb.Gettext, "fr", fn ->
        assert render_number(%{number: 2_500, locale: :current}) =~ "2#{@nbsp}500"
      end)
    end
  end
end
