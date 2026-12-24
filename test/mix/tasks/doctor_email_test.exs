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
end
