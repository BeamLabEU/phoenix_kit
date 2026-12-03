defmodule PhoenixKitWeb.Components.MediaBrowserNoFoldersTranslationsTest do
  @moduledoc """
  The folder dialog's "No folders yet" is written in every shipped language.
  """
  use ExUnit.Case, async: true

  @locales ~w(de es et fr it pl ru uk zh)

  test "the message is translated in every language" do
    for locale <- @locales do
      text =
        Gettext.with_locale(PhoenixKitWeb.Gettext, locale, fn ->
          Gettext.gettext(PhoenixKitWeb.Gettext, "No folders yet")
        end)

      assert text != "No folders yet", locale
    end
  end
end
