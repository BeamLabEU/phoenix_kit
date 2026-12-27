defmodule Mix.Tasks.PhoenixKit.DoctorEmailTest do
  @moduledoc """
  `mix phoenix_kit.doctor`, "Email": phx.new's `config :swoosh, :api_client,
  false` (dev.exs) makes every Amazon SES / Brevo send fail, and the built-in
  `noreply@localhost` sender is refused by a real relay. Both used to be found
  only by a failed send.
  """
  use ExUnit.Case, async: true

  alias Mix.Tasks.PhoenixKit.Doctor

  test "a configured client and a real sender pass" do
    assert {:pass, _} = Doctor.email_verdict(Swoosh.ApiClient.Finch, "support@acme.com")
  end

  test "an API client switched off is named, with the line to write" do
    assert {:warn, message} = Doctor.email_verdict(false, "support@acme.com")
    assert message =~ "config :swoosh, :api_client is false"
    assert message =~ "Swoosh.ApiClient.Finch"

    assert {:warn, _} = Doctor.email_verdict(nil, "support@acme.com")
  end

  test "the built-in placeholder sender is named" do
    assert {:warn, message} = Doctor.email_verdict(Swoosh.ApiClient.Finch, "noreply@localhost")
    assert message =~ "noreply@localhost"
    assert message =~ "Sender Identity"
  end

  describe "where the mail goes" do
    test "a switched-off client next to the Local adapter (stock phx.new dev) passes" do
      assert {:pass, _} =
               Doctor.email_verdict(false, "noreply@localhost", {:mailer, Swoosh.Adapters.Local})
    end

    test "an SMTP adapter or SMTP integration does not need the API client" do
      assert {:pass, _} =
               Doctor.email_verdict(false, "support@acme.com", {:mailer, Swoosh.Adapters.SMTP})

      assert {:pass, _} = Doctor.email_verdict(false, "support@acme.com", {:integration, "smtp"})
    end

    test "adapters that never use the API client pass with it switched off" do
      for adapter <- [
            Swoosh.Adapters.Mua,
            Swoosh.Adapters.ExAwsAmazonSES,
            Swoosh.Adapters.ProtonBridge,
            Swoosh.Adapters.Sandbox,
            Swoosh.Adapters.Sendmail
          ] do
        assert {:pass, _} = Doctor.email_verdict(false, "support@acme.com", {:mailer, adapter}),
               "#{inspect(adapter)} was said to need the API client"
      end
    end

    test "the Sandbox adapter, like Test, takes the placeholder sender" do
      assert {:pass, _} =
               Doctor.email_verdict(
                 false,
                 "noreply@localhost",
                 {:mailer, Swoosh.Adapters.Sandbox}
               )
    end

    test "a mailer with no adapter read is judged as one that may need the client" do
      assert {:warn, _} = Doctor.email_verdict(false, "support@acme.com", {:mailer, nil})
    end

    test "an Amazon SES integration or static HTTP adapter with the client off is named" do
      assert {:warn, message} =
               Doctor.email_verdict(false, "support@acme.com", {:integration, "aws_ses"})

      assert message =~ "config :swoosh, :api_client is false"

      assert {:warn, _} =
               Doctor.email_verdict(nil, "support@acme.com", {:mailer, Swoosh.Adapters.AmazonSES})
    end

    test "the placeholder sender is named for a real relay, not for the Local adapter" do
      assert {:warn, message} =
               Doctor.email_verdict(
                 Swoosh.ApiClient.Finch,
                 "noreply@localhost",
                 {:integration, "aws_ses"}
               )

      assert message =~ "noreply@localhost"

      assert {:warn, _} =
               Doctor.email_verdict(
                 Swoosh.ApiClient.Finch,
                 "app@localhost.localdomain",
                 {:integration, "aws_ses"}
               )
    end
  end
end
