defmodule PhoenixKit.Modules.Languages.DisplayNameTest do
  @moduledoc """
  `Languages.display_name/2` and `native_display_name/2`: a language that is the
  only enabled variant of its language shows without its region; two variants
  keep theirs; the `languages_always_show_region` setting keeps every region.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.Modules.Languages
  alias PhoenixKit.Test.LanguageSettings

  setup do
    LanguageSettings.multilingual!()
  end

  # Stores the enabled languages under the names the predefined list gives them.
  defp enable(codes) do
    languages =
      codes
      |> Enum.with_index()
      |> Enum.map(fn {code, index} ->
        %{
          "code" => code,
          "name" => Languages.get_predefined_language(code).name,
          "is_enabled" => true,
          "is_default" => index == 0,
          "position" => index
        }
      end)

    PhoenixKit.Cache.put(:settings, "languages_config", %{"languages" => languages})
  end

  defp always_show_region(value),
    do: PhoenixKit.Cache.put(:settings, Languages.always_show_region_key(), to_string(value))

  test "the only enabled English shows without its region" do
    enable(["en-US", "fr-FR"])

    assert Languages.display_name("en-US") == "English"
    assert Languages.display_name(hd(Languages.get_enabled_languages())) == "English"
    assert Languages.native_display_name("en-US") == "English"
    assert Languages.display_name("fr-FR") == "French"
    assert Languages.native_display_name("fr-FR") == "Français"
  end

  test "two enabled Englishes keep their regions, other languages still collapse" do
    enable(["en-US", "en-GB", "de-DE"])

    assert Languages.display_name("en-US") == "English (United States)"
    assert Languages.display_name("en-GB") == "English (United Kingdom)"
    assert Languages.native_display_name("en-GB") == "English (UK)"
    assert Languages.display_name("de-DE") == "German"
  end

  test "native names collapse in their own language" do
    enable(["de-DE", "es-MX", "pt-BR"])

    assert Languages.native_display_name("de-DE") == "Deutsch"
    assert Languages.native_display_name("es-MX") == "Español"
    assert Languages.native_display_name("pt-BR") == "Português"

    enable(["de-DE", "de-AT"])
    assert Languages.native_display_name("de-DE") == "Deutsch (Deutschland)"
    assert Languages.native_display_name("de-AT") == "Deutsch (Österreich)"
  end

  test "the setting keeps every region" do
    enable(["en-US", "fr-FR"])
    always_show_region(true)

    assert Languages.always_show_region?()
    assert Languages.display_name("en-US") == "English (United States)"
    assert Languages.native_display_name("fr-FR") == "Français (France)"
    assert Languages.display_name("en-US", always_show_region: false) == "English"
  end

  test "the setting is off by default" do
    refute Languages.always_show_region?()
  end

  test "a code without a region keeps its name as it is" do
    enable(["ja", "en-US"])

    assert Languages.display_name("ja") == "Japanese"
    assert Languages.native_display_name("ja") == "日本語"
    assert Languages.display_name(%{code: "fr", name: "French"}) == "French"

    assert Languages.display_name(%{code: "zh", name: "Chinese (Simplified)"}) ==
             "Chinese (Simplified)"
  end

  test "languages listed alongside count as variants too" do
    enable(["en-US"])

    assert Languages.display_name("en-US") == "English"
    assert Languages.display_name("en-US", alongside: ["en-GB"]) == "English (United States)"

    assert Languages.display_name("en-GB", alongside: [%{code: "en-US"}]) ==
             "English (United Kingdom)"
  end

  test "with the switch off the site's language shows without its region" do
    PhoenixKit.Cache.put(:settings, "languages_enabled", "false")

    assert Languages.display_name("en-US") == "English"
    assert Languages.native_display_name("de-AT") == "Deutsch"
  end

  test "string-keyed maps, unknown codes and nil" do
    enable(["en-US"])

    assert Languages.display_name(%{"code" => "en-US", "name" => "English (United States)"}) ==
             "English"

    assert Languages.display_name("xx-YY") == "xx-YY"
    assert Languages.display_name(%{code: "fil-PH", name: "Filipino (Philippines)"}) == "Filipino"
    assert Languages.display_name(nil) == nil
  end

  test "the multilang form tabs follow the rule" do
    enable(["en-US", "de-DE"])

    assert ["English", "German"] =
             PhoenixKit.Utils.Multilang.build_language_tabs() |> Enum.map(& &1.name)

    enable(["en-US", "de-DE", "en-GB"])

    assert ["English (United States)", "German", "English (United Kingdom)"] =
             PhoenixKit.Utils.Multilang.build_language_tabs() |> Enum.map(& &1.name)

    always_show_region(true)

    assert ["English (United States)", "German (Germany)", "English (United Kingdom)"] =
             PhoenixKit.Utils.Multilang.build_language_tabs() |> Enum.map(& &1.name)
  end
end
