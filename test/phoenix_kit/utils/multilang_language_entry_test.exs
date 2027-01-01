defmodule PhoenixKit.Utils.MultilangLanguageEntryTest do
  @moduledoc """
  `Multilang.language_entry/3`: exact code, then base code, then a same-base
  dialect, deterministic among several.
  """
  use ExUnit.Case, async: true

  alias PhoenixKit.Utils.Multilang

  doctest PhoenixKit.Utils.Multilang, only: [language_entry: 3]

  @en %{"name" => "Pen"}
  @us %{"name" => "Pen (US)"}
  @gb %{"name" => "Pen (GB)"}

  test "the exact code first" do
    assert Multilang.language_entry(%{"en" => @en, "en-US" => @us}, "en-US") == @us
  end

  test "then the base code" do
    assert Multilang.language_entry(%{"en" => @en, "en-GB" => @gb}, "en-US") == @en
  end

  test "then a same-base dialect: :prefer, else the first by code" do
    entries = %{"en-US" => @us, "en-GB" => @gb}
    assert Multilang.language_entry(entries, "en-AU") == @gb
    assert Multilang.language_entry(entries, "en-AU", prefer: "en-US") == @us
    # A preference that is not among them changes nothing.
    assert Multilang.language_entry(entries, "en-AU", prefer: "et") == @gb
  end

  test "siblings: false stops after exact and base" do
    assert Multilang.language_entry(%{"en-GB" => @gb}, "en-US", siblings: false) == nil
    assert Multilang.language_entry(%{"en" => @en}, "en-US", siblings: false) == @en
  end

  test "keys that are not language entries are never returned" do
    data = %{"_primary_language" => "en", "en" => "not a map"}
    assert Multilang.language_entry(data, "en") == nil
  end

  describe "values:" do
    @names %{
      "et" => "Pliiats",
      "es-MX" => "Lápiz (MX)",
      "es-ES" => "Lápiz",
      "en" => %{"name" => "Pen"}
    }

    test ":strings reads a map of language code to text, with the same fallbacks" do
      assert Multilang.language_entry(@names, "et", values: :strings) == "Pliiats"
      assert Multilang.language_entry(@names, "et-EE", values: :strings) == "Pliiats"
      assert Multilang.language_entry(@names, "es", values: :strings) == "Lápiz"

      assert Multilang.language_entry(@names, "es", values: :strings, prefer: "es-MX") ==
               "Lápiz (MX)"

      assert Multilang.language_entry(@names, "es-AR", values: :strings, siblings: false) == nil
    end

    test ":strings skips maps, :maps (the default) skips strings, :any takes both" do
      assert Multilang.language_entry(@names, "en", values: :strings) == nil
      assert Multilang.language_entry(@names, "et") == nil
      assert Multilang.language_entry(@names, "et", values: :maps) == nil
      assert Multilang.language_entry(@names, "en", values: :any) == %{"name" => "Pen"}
      assert Multilang.language_entry(@names, "et", values: :any) == "Pliiats"
    end

    test "the primary-language marker is never an entry" do
      data = %{"_primary_language" => "en"}
      assert Multilang.language_entry(data, "_primary_language", values: :strings) == nil
      assert Multilang.language_entry(data, "_primary_language", values: :any) == nil
    end

    test "other values are never entries" do
      data = %{"et" => 3, "et-EE" => nil, "ru" => ["x"]}
      assert Multilang.language_entry(data, "et", values: :any) == nil
      assert Multilang.language_entry(data, "ru", values: :any) == nil
    end

    test "an unknown option raises" do
      assert_raise ArgumentError, ~r/:values must be/, fn ->
        Multilang.language_entry(@names, "et", values: :text)
      end
    end
  end

  test "nil, empty string, and non-string input give nil" do
    assert Multilang.language_entry(nil, "en") == nil
    assert Multilang.language_entry(%{"en" => @en}, nil) == nil
    assert Multilang.language_entry(%{"en" => @en}, "") == nil
  end

  test "get_language_data/2 with no language code reads \"en\", as before" do
    data = %{"_primary_language" => "et", "et" => %{"n" => "E"}, "en" => %{"n" => "P"}}
    assert Multilang.get_language_data(data, nil) == %{"n" => "P"}
    assert Multilang.get_raw_language_data(data, nil) == %{"n" => "P"}
  end

  test "get_language_data/2 still resolves through it" do
    data = %{
      "_primary_language" => "en-US",
      "en-US" => %{"name" => "P", "d" => "x"},
      "et" => %{"name" => "E"}
    }

    assert Multilang.get_language_data(data, "et-EE") == %{"name" => "E", "d" => "x"}
  end
end
