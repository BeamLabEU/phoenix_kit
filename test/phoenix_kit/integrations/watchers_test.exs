defmodule PhoenixKit.Integrations.WatchersTest do
  @moduledoc """
  The parts of `PhoenixKit.Integrations.Watchers` that need no database: which
  change of status is a connection breaking, what the notice says, and that it
  says it in every shipped language. The rest is in
  `test/integration/integrations/watchers_test.exs`.
  """

  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias PhoenixKit.Integrations.Watchers
  alias PhoenixKit.Notifications.Types
  alias PhoenixKit.Utils.RecipientLocale

  @msgids [
    "Connections stopped working",
    "A connection made by signing in to an account (Google and the like) stopped working and needs to be connected again. It is noticed at the first request that is refused.",
    "The connection “Google Drive” stopped working.",
    "The connection “%{name}” stopped working. Connect it again.",
    "Who is told when a connection stops working",
    "This covers connections made by signing in to an account (Google and the like). The notification comes at the first request that is refused, unless the person switched this kind off in their notification settings. Owners and people with the System Integrations permission can be chosen.",
    "Nobody chosen: every Owner is told",
    "None of the chosen people is active: every active Owner is told",
    "Who is told was saved",
    "Nothing was saved. Reload the page and choose again."
  ]

  describe "definitive?/1" do
    test "the provider refusing the refresh token, or there being none, is final" do
      for reason <- [{:refresh_failed, 400}, {:refresh_failed, 401}, :no_refresh_token] do
        assert Watchers.definitive?(reason), inspect(reason)
      end
    end

    test "anything else may pass, or is not the provider's answer" do
      for reason <- [
            {:refresh_failed, 429},
            {:refresh_failed, 500},
            {:refresh_failed, 503},
            {:refresh_failed, 403},
            {:refresh_failed, 200},
            %Req.TransportError{reason: :econnrefused},
            :client_credentials_not_configured,
            :unknown_provider,
            :not_configured
          ] do
        refute Watchers.definitive?(reason), inspect(reason)
      end
    end
  end

  describe "untold?/1" do
    test "a connection that has worked, and whose watchers were not told, is news" do
      assert Watchers.untold?(%{"connected_at" => "2026-01-01T00:00:00Z", "status" => "error"})
      assert Watchers.untold?(%{"access_token" => "token", "status" => "configured"})
    end

    test "not once they were told" do
      refute Watchers.untold?(%{
               "connected_at" => "2026-01-01T00:00:00Z",
               "alert_sent_at" => "2026-01-02T00:00:00Z"
             })
    end

    test "nor for one disconnected since, or never connected" do
      refute Watchers.untold?(%{"status" => "disconnected", "client_id" => "client"})
      refute Watchers.untold?(%{"status" => "error", "client_id" => "client"})
      refute Watchers.untold?(%{"access_token" => "", "connected_at" => nil})
    end
  end

  describe "notify_broken/3" do
    test "answers 0 when the watchers cannot be told, logging the class of failure only" do
      # This module has no database connection checked out, so reading the
      # watchers fails.
      log =
        capture_log(fn ->
          assert Watchers.notify_broken(Ecto.UUID.generate(), "google", "SECRET-NAME") == 0
        end)

      assert log =~ "the watchers could not be told"
      refute log =~ "SECRET-NAME"
    end
  end

  describe "the notification type" do
    test "is a core type, on by default, that owns no activity action" do
      type = Types.find("integrations")

      assert type.label == "Connections stopped working"
      assert type.description =~ "signing in to an account"
      refute type.description =~ "mail"
      assert type.default == true
      assert type.actions == []
      assert type.sub_types == []
      assert type.example == "The connection “Google Drive” stopped working."
    end
  end

  describe "message/2" do
    test "names the connection" do
      assert message("en", "google", "Google Drive") ==
               "The connection “Google Drive” stopped working. Connect it again."
    end

    test "names the provider when the connection has no name of its own" do
      for name <- ["", "default", nil] do
        assert message("en", "google", name) ==
                 "The connection “Google” stopped working. Connect it again.",
               "for #{inspect(name)}"
      end
    end

    test "falls back to the provider key for a provider that is not registered" do
      assert message("en", "gone_provider", "") ==
               "The connection “gone_provider” stopped working. Connect it again."
    end

    test "is in the language it is rendered for" do
      assert message("et", "google", "Drive") =~ "Drive"
      refute message("et", "google", "Drive") =~ "stopped working"
      assert message("ru", "google", "Drive") =~ ~r/[а-я]/u
    end
  end

  describe "translations" do
    test "every shipped language translates every new line, keeping the placeholders" do
      for locale <- Gettext.known_locales(PhoenixKitWeb.Gettext), locale != "en" do
        path = Path.join(["priv", "gettext", locale, "LC_MESSAGES", "default.po"])
        translations = translations(path)

        for msgid <- @msgids do
          msgstr = Map.get(translations, msgid, "")

          assert msgstr != "", "#{locale}: no translation of #{inspect(msgid)}"
          assert msgstr != msgid, "#{locale}: #{inspect(msgid)} is left in English"

          assert String.contains?(msgstr, "%{name}") == String.contains?(msgid, "%{name}"),
                 "#{locale}: placeholder lost or added in #{inspect(msgid)}"
        end
      end
    end

    test "every new line is in the template" do
      template = translations(Path.join(["priv", "gettext", "default.pot"]))

      for msgid <- @msgids do
        assert Map.has_key?(template, msgid), "not in default.pot: #{inspect(msgid)}"
      end
    end
  end

  defp message(locale, provider_key, name) do
    RecipientLocale.in_locale(locale, fn -> Watchers.message(provider_key, name) end)
  end

  defp translations(path) do
    {:ok, po} = Expo.PO.parse_file(path)

    for %Expo.Message.Singular{msgid: msgid, msgstr: msgstr} <- po.messages, into: %{} do
      {IO.iodata_to_binary(msgid), IO.iodata_to_binary(msgstr)}
    end
  end
end
