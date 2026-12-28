defmodule PhoenixKitWeb.Live.Settings.EmailSendingSendErrorTest do
  @moduledoc """
  What the "send test email" action of `/admin/settings/email-sending` shows and
  logs when the send fails: a sentence on the page, the reason with its
  credentials hidden in the log.
  """

  # async: false — swaps the global `:swoosh, :api_client`, and the answer has
  # to reach the LiveView process, so it travels through the application env.
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Integrations
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Routes

  @path Routes.path("/admin/settings/email-sending")

  # No known prefix, so only the shape of the term can give it away.
  @secret "zz-opaque-9f3c1a\n"
  @visible "zz-opaque-9f3c1a"

  defmodule ApiClient do
    @moduledoc false
    @behaviour Swoosh.ApiClient

    @impl true
    def post(_url, _headers, _body, _email),
      do: Application.fetch_env!(:phoenix_kit, :test_send_error_answer)
  end

  setup %{conn: conn} do
    original = Application.get_env(:swoosh, :api_client)
    Application.put_env(:swoosh, :api_client, ApiClient)

    on_exit(fn ->
      Application.put_env(:swoosh, :api_client, original)
      Application.delete_env(:phoenix_kit, :test_send_error_answer)
    end)

    {:ok, %{uuid: uuid}} = Integrations.add_connection("brevo_api", "send-errors")
    {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => @visible})
    :ok = Integrations.record_validation(uuid, :ok)
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", uuid)

    {user, _token} = create_admin_user()
    %{conn: log_in_user(conn, user)}
  end

  defp send_test(conn, answer) do
    Application.put_env(:phoenix_kit, :test_send_error_answer, answer)
    {:ok, view, _html} = live(conn, @path)

    with_log(fn ->
      view
      |> element("form[phx-submit=\"send_test_email\"]")
      |> render_submit(%{"recipient" => "ops@example.com"})

      # The message alone: the rest of the page has its own wording.
      view |> element("#flash-error") |> render()
    end)
  end

  test "a key the HTTP client refused is on neither the page nor the log", %{conn: conn} do
    reason =
      Finch.HTTPError.from_mint(%Mint.HTTPError{
        reason: {:invalid_header_value, "api-key", @secret},
        module: Mint.HTTP1
      })

    {html, log} = send_test(conn, {:error, reason})

    refute html =~ @visible
    refute log =~ @visible
    assert html =~ "nothing was sent"
    refute html =~ "invalid_header_value"
    assert log =~ "invalid_header_value"
  end

  test "a connection that broke off says the message may have been sent", %{conn: conn} do
    {html, log} = send_test(conn, {:error, %Mint.TransportError{reason: :closed}})

    assert html =~ "may have been sent"
    refute html =~ "TransportError"
    assert log =~ "TransportError"
  end

  test "a server that cannot be reached is named as such", %{conn: conn} do
    {html, _log} = send_test(conn, {:error, %Mint.TransportError{reason: :nxdomain}})

    assert html =~ "Could not connect"
    refute html =~ "nxdomain"
    refute html =~ "may have been sent"
  end

  test "rejected credentials are named, without the provider's text", %{conn: conn} do
    body = JSON.encode!(%{"code" => "unauthorized", "message" => "Key #{@visible} not found"})
    {html, log} = send_test(conn, {:ok, 401, [], body})

    assert html =~ "rejected the credentials"
    refute html =~ @visible
    assert log =~ "401"
  end

  test "a refusal quotes the provider, with addresses masked", %{conn: conn} do
    body = JSON.encode!(%{"message" => "sender boss@example.com is not verified"})
    {html, _log} = send_test(conn, {:ok, 400, [], body})

    assert html =~ "is not verified"
    assert html =~ "b***@example.com"
    refute html =~ "boss@"
    refute html =~ "%{"
  end

  test "an unknown reason gets the general text and goes to the log", %{conn: conn} do
    {html, log} = send_test(conn, {:error, {:something_nobody_planned, %{a: 1}}})

    assert html =~ "server log"
    refute html =~ "something_nobody_planned"
    assert log =~ "something_nobody_planned"
  end
end
