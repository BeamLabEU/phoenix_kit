defmodule PhoenixKit.Integration.Email.DoctorEmailCheckTest do
  @moduledoc """
  `mix phoenix_kit.doctor`, "Email", as the task runs it: with `update_mode` on,
  under which `PhoenixKit.Settings` answers every read with its default. The
  check read the sender and the Default Integration that way, so it never saw
  what an admin saved: a site with a real Sender Identity was warned about
  `noreply@localhost`, and a site sending through an Amazon SES or Brevo
  Default Integration with the Swoosh API client off passed.
  """
  use PhoenixKit.DataCase, async: false

  alias Mix.Tasks.PhoenixKit.Doctor
  alias PhoenixKit.Integrations
  alias PhoenixKit.Settings

  setup do
    update_mode = Application.fetch_env(:phoenix_kit, :update_mode)
    api_client = Application.fetch_env(:swoosh, :api_client)

    on_exit(fn ->
      restore(:phoenix_kit, :update_mode, update_mode)
      restore(:swoosh, :api_client, api_client)
    end)

    :ok
  end

  defp restore(app, key, {:ok, value}), do: Application.put_env(app, key, value)
  defp restore(app, key, :error), do: Application.delete_env(app, key)

  test "the Sender Identity saved in the admin panel is the sender the check names" do
    {:ok, _} = Settings.update_setting("from_email", "support@acme.example")
    Application.put_env(:phoenix_kit, :update_mode, true)

    assert {_status, message} = Doctor.check_email()
    assert message =~ "support@acme.example"
    refute message =~ "noreply@localhost"
    # Lifted for the reads only.
    assert Application.get_env(:phoenix_kit, :update_mode) == true
  end

  test "a Default Integration that sends over HTTP is seen, and the client that is off named" do
    {:ok, _} = Settings.update_setting("from_email", "support@acme.example")
    {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "default sender")
    {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", uuid)

    Application.put_env(:swoosh, :api_client, false)
    Application.put_env(:phoenix_kit, :update_mode, true)

    assert {:warn, message} = Doctor.check_email()
    assert message =~ "config :swoosh, :api_client is false"
  end
end
