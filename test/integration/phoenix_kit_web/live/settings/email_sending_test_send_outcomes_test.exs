defmodule PhoenixKitWeb.Live.Settings.EmailSendingTestSendOutcomesTest.QueuingProvider do
  @moduledoc false
  # An email provider that takes every message over for later delivery.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, _opts), do: email
  @impl true
  def maybe_enqueue(_email, _opts), do: {:queued, "queue-ref"}
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKitWeb.Live.Settings.EmailSendingTestSendOutcomesTest.RefusingAdapter do
  @moduledoc false
  # A relay that refuses the message and repeats the recipient in its answer.
  use Swoosh.Adapter

  @impl true
  def deliver(email, _config) do
    [{_name, address} | _] = email.to
    {:error, "550 #{address} rejected"}
  end
end

defmodule PhoenixKitWeb.Live.Settings.EmailSendingTestSendOutcomesTest do
  @moduledoc """
  What "Send test email" says for each answer of `Mailer.deliver_email/2` that
  is not a plain send: the local mailbox being off, a hand-over to the send
  queue, Swoosh without an HTTP client, and a relay's refusal (whose text must
  not show a full address).
  """
  # Swaps the mailer's adapter, the email provider and Swoosh's client (global app env).
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Integrations
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes
  alias PhoenixKitWeb.Live.Settings.EmailSendingTestSendOutcomesTest.QueuingProvider
  alias PhoenixKitWeb.Live.Settings.EmailSendingTestSendOutcomesTest.RefusingAdapter

  @path Routes.path("/admin/settings/email-sending")

  setup %{conn: conn} do
    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  defp put_env(app, key, value) do
    previous = Application.fetch_env(app, key)

    on_exit(fn ->
      case previous do
        {:ok, v} -> Application.put_env(app, key, v)
        :error -> Application.delete_env(app, key)
      end
    end)

    Application.put_env(app, key, value)
  end

  defp send_test(conn, recipient \\ "ops@example.com") do
    {:ok, view, _html} = live(conn, @path)

    {html, _log} =
      with_log(fn ->
        view
        |> element("form[phx-submit=\"send_test_email\"]")
        |> render_submit(%{"recipient" => recipient})
      end)

    html
  end

  test "the local dev mailbox being off is not reported as sent", %{conn: conn} do
    put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: Swoosh.Adapters.Local)

    html = send_test(conn)

    assert html =~ "the local dev mailbox is off"
    refute html =~ "Test email sent to"
  end

  test "a message the send queue took over is reported as queued, not sent", %{conn: conn} do
    put_env(:phoenix_kit, :email_provider, QueuingProvider)

    html = send_test(conn)

    assert html =~ "handed to the send queue"
    refute html =~ "Test email sent to"
  end

  test "Swoosh without an HTTP client names the config line", %{conn: conn} do
    put_env(:swoosh, :api_client, false)
    {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "brevo outcomes")
    {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"})
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", uuid)

    html = send_test(conn)

    assert html =~ "Swoosh has no HTTP client"
    refute html =~ "Test email sent to"
  end

  test "a relay's refusal is shown with the address masked", %{conn: conn} do
    put_env(:phoenix_kit, PhoenixKit.Mailer, adapter: RefusingAdapter)

    html = send_test(conn)

    assert html =~ "Could not send test email"
    assert html =~ "o***@example.com rejected"
    refute html =~ "ops@example.com rejected"
  end
end
