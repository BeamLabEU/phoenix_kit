defmodule PhoenixKit.Utils.NumberFormatMoneyTest do
  @moduledoc """
  `Number.format_money/3`: `format/2`'s separators, the currency's sign where
  the language puts it, and the currency's decimals.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Number

  doctest PhoenixKit.Utils.Number, only: [format_money: 3]

  @nbsp "\u00A0"

  test "the sign's place follows the language" do
    amount = Decimal.new("1234.5")
    assert Number.format_money(amount, "USD") == "$1,234.50"
    assert Number.format_money(amount, "USD", locale: "en-GB") == "$1,234.50"
    assert Number.format_money(amount, "EUR", locale: "de") == "1.234,50#{@nbsp}€"
    assert Number.format_money(amount, "EUR", locale: "et") == "1#{@nbsp}234,50#{@nbsp}€"
    assert Number.format_money(amount, "RUB", locale: "ru") == "1#{@nbsp}234,50#{@nbsp}₽"
    assert Number.format_money(amount, "EUR", locale: "nl") == "€#{@nbsp}1.234,50"
    assert Number.format_money(amount, "GBP", locale: "zh") == "£1,234.50"
  end

  test "a currency without a sign here is written as its code" do
    assert Number.format_money(5, "CHF") == "CHF#{@nbsp}5.00"
    assert Number.format_money(5, "sek", locale: "de") == "5,00#{@nbsp}SEK"
  end

  test "decimals: two by default, none for a currency without cents" do
    assert Number.format_money(5, "USD") == "$5.00"
    assert Number.format_money(1.005, "USD") == "$1.01"
    assert Number.format_money(1500.4, "JPY") == "¥1,500"
    assert Number.format_money(5, "XOF") == "XOF#{@nbsp}5"
    assert Number.format_money(5, "USD", decimals: 0) == "$5"
  end

  test "a currency divided into thousandths shows all three decimals" do
    assert Number.format_money(Decimal.new("1.234"), "KWD") == "KWD#{@nbsp}1.234"
    assert Number.format_money(5, "TND", locale: "fr") == "5,000#{@nbsp}TND"
    assert Number.format_money(Decimal.new("1.234"), "KWD", decimals: 2) == "KWD#{@nbsp}1.23"
  end

  test "max_decimals rounds further and drops trailing zeros down to decimals" do
    assert Number.format_money(Decimal.new("0.000031234"), "USD", max_decimals: 5) == "$0.00003"
    assert Number.format_money(Decimal.new("1.5"), "USD", max_decimals: 5) == "$1.50"
    assert Number.format_money(Decimal.new("1.23456"), "USD", max_decimals: 4) == "$1.2346"
    assert Number.format_money(Decimal.new("2"), "USD", decimals: 0, max_decimals: 4) == "$2"

    assert Number.format_money(Decimal.new("0.0005"), "EUR", locale: "et", max_decimals: 5) ==
             "0,0005#{@nbsp}€"

    # A max below the minimum is the minimum.
    assert Number.format_money(1.5, "USD", max_decimals: 1) == "$1.50"
  end

  test "negative amounts carry the sign first; a rounded-away one has none" do
    assert Number.format_money(-5, "USD") == "-$5.00"
    assert Number.format_money(-5, "EUR", locale: "de") == "-5,00#{@nbsp}€"
    assert Number.format_money(-0.001, "USD") == "$0.00"
  end

  test "not an amount is zero" do
    assert Number.format_money(nil, "USD") == "$0.00"
    assert Number.format_money(Decimal.new("NaN"), "USD") == "$0.00"
    assert Number.format_money("12", "EUR", locale: "de") == "0,00#{@nbsp}€"
  end

  test ":current reads the page's language, and a blank locale is English" do
    Gettext.with_locale(PhoenixKitWeb.Gettext, "de", fn ->
      assert Number.format_money(1234.5, "EUR", locale: :current) == "1.234,50#{@nbsp}€"
    end)

    assert Number.format_money(1234.5, "USD", locale: "  ") == "$1,234.50"
  end
end
