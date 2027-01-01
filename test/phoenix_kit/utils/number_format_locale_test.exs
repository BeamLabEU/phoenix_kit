defmodule PhoenixKit.Utils.NumberFormatLocaleTest do
  @moduledoc """
  `Number.format/2`: grouping and decimal mark by language. Without a locale
  the output is `format/1`'s.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Number

  doctest PhoenixKit.Utils.Number, only: [format: 2, separators: 1, format_short: 1]

  @nbsp "\u00A0"

  describe "format/2 without a locale" do
    test "matches format/1 for non-negative integers" do
      for n <- [0, 7, 999, 1_000, 1_234_567, 10_000_000] do
        assert Number.format(n, []) == Number.format(n)
      end
    end

    test "Decimal edge cases: zero with an exponent, long coefficients" do
      assert Number.format(Decimal.new("0E+3"), []) == "0"
      assert Number.format(Decimal.new("1E+3"), []) == "1,000"

      assert Number.format(Decimal.new("10000000000000000000000000000001"), []) ==
               "10,000,000,000,000,000,000,000,000,000,001"

      assert Number.format(Decimal.new("10000000000000000000000000000001"), decimals: 0) ==
               "10,000,000,000,000,000,000,000,000,000,001"
    end

    test "groups negatives without a stray separator (format/1 writes \"-,123\")" do
      assert Number.format(-123, []) == "-123"
      assert Number.format(-1_234, []) == "-1,234"
    end

    test "floats and Decimals keep their digits; :decimals rounds and pads" do
      assert Number.format(1234.5, []) == "1,234.5"
      assert Number.format(Decimal.new("1234.50"), []) == "1,234.50"
      assert Number.format(5, decimals: 2) == "5.00"
      assert Number.format(1234.5678, decimals: 2) == "1,234.57"
      assert Number.format(1234.5, decimals: 0) == "1,235"
    end

    test "a value that rounds to zero has no sign" do
      assert Number.format(-0.001, decimals: 2) == "0.00"
    end

    test "anything else is 0" do
      assert Number.format(nil, locale: "et") == "0"
      assert Number.format("12", []) == "0"
    end
  end

  describe "format/2 with a locale" do
    test "English: comma and point" do
      assert Number.format(1_234_567.25, locale: "en-US") == "1,234,567.25"
    end

    test "German and the like: point and comma" do
      assert Number.format(1_234_567.25, locale: "de") == "1.234.567,25"
      assert Number.format(1_234, locale: "it") == "1.234"
    end

    test "Estonian, Russian, Polish: no-break space and comma" do
      for locale <- ~w(et ru pl uk) do
        assert Number.format(1_234_567.5, locale: locale) == "1#{@nbsp}234#{@nbsp}567,5"
      end
    end

    test "French: a narrow no-break space" do
      assert Number.format(1_234_567.5, locale: "fr") == "1\u202F234\u202F567,5"
    end

    test ":current reads the Gettext locale" do
      Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
        assert Number.format(128_000, locale: :current) == "128#{@nbsp}000"
      end)

      Gettext.with_locale(PhoenixKitWeb.Gettext, "en", fn ->
        assert Number.format(128_000, locale: :current) == "128,000"
      end)
    end
  end

  describe "separators/1" do
    test "a region can differ from its language; case and underscores do not matter" do
      assert Number.separators("EN_gb") == {",", "."}
      assert Number.separators("de") == {".", ","}
      assert Number.separators("de-AT") == {@nbsp, ","}
      assert Number.separators("es-MX") == {",", "."}
      assert Number.separators("et-EE") == {@nbsp, ","}

      for locale <- [nil, "", "nope"], do: assert(Number.separators(locale) == {",", "."})
    end
  end
end
