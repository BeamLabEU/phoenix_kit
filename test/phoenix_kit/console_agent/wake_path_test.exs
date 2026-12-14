defmodule PhoenixKit.ConsoleAgent.WakePathTest do
  # The wake route is mounted under the URL prefix only (`PhoenixKitWeb.Integration`), so the
  # path a check-in reports must never carry a locale segment, whatever the process's
  # Gettext locale and however the site serves its primary language.
  use ExUnit.Case, async: false

  alias PhoenixKit.ConsoleAgent.CheckIn
  alias PhoenixKit.Test.LanguageSettings
  alias PhoenixKit.Utils.Routes

  setup do
    LanguageSettings.multilingual!(languages: ["en", "et"])
    previous = Gettext.get_locale(PhoenixKitWeb.Gettext)
    on_exit(fn -> Gettext.put_locale(PhoenixKitWeb.Gettext, previous) end)
    :ok
  end

  test "an admin's translated page does not put its locale into the wake path" do
    Gettext.put_locale(PhoenixKitWeb.Gettext, "et")

    # The page's own links do carry it: the case the wake path must not follow.
    assert Routes.path("/console/wake") =~ "/et/"
    assert CheckIn.wake_path() == Routes.url_prefix() <> "/console/wake"
  end

  test "a primary language served with a prefix does not put it into the wake path" do
    Gettext.put_locale(PhoenixKitWeb.Gettext, "en")

    assert Routes.path("/console/wake") =~ "/en/"
    assert CheckIn.wake_path() == Routes.url_prefix() <> "/console/wake"
  end
end
