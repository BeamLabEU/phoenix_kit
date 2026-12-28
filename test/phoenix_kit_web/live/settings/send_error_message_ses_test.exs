defmodule PhoenixKitWeb.Live.Settings.SendErrorMessageSesTest do
  @moduledoc """
  The test-send message for what the two Amazon SES adapters of Swoosh really
  return, built from a provider's answer.
  """

  # async: false — swaps the global `:swoosh, :api_client`.
  use ExUnit.Case, async: false

  import Swoosh.Email

  alias PhoenixKitWeb.Live.Settings.SendErrorMessage
  alias Swoosh.Adapters.AmazonSES
  alias Swoosh.Adapters.AmazonSESV2

  defmodule ApiClient do
    @moduledoc false
    @behaviour Swoosh.ApiClient

    @impl true
    def post(_url, _headers, _body, _email), do: Process.get(:ses_answer)
  end

  @config [region: "eu-west-1", access_key: "AKIAEXAMPLEEXAMPLE00", secret: "invented"]

  setup do
    original = Application.get_env(:swoosh, :api_client)
    Application.put_env(:swoosh, :api_client, ApiClient)
    on_exit(fn -> Application.put_env(:swoosh, :api_client, original) end)
  end

  defp flash(adapter, answer) do
    Process.put(:ses_answer, answer)

    email =
      new() |> from("a@example.com") |> to("b@example.com") |> subject("t") |> text_body("t")

    {:error, reason} = adapter.deliver(email, @config)
    SendErrorMessage.flash(reason)
  end

  defp xml(code, message),
    do:
      "<ErrorResponse><Error><Code>#{code}</Code><Message>#{message}</Message></Error></ErrorResponse>"

  test "v1: a server failure may have sent the message" do
    for {status, body} <- [
          {500, xml("InternalFailure", "An internal error.")},
          {503, xml("ServiceUnavailable", "Try again.")},
          {504, "<html><body>gateway timeout</body></html>"}
        ] do
      text = flash(AmazonSES, {:ok, status, [], body})
      assert text =~ "may have been sent", "#{status}: #{text}"
    end
  end

  test "v1: a refusal keeps the code and the provider's words" do
    text = flash(AmazonSES, {:ok, 400, [], xml("MessageRejected", "Address not verified.")})
    assert text =~ "MessageRejected – Address not verified."
  end

  test "v2: a refusal keeps the code and the provider's words" do
    headers = [{"x-amzn-errortype", "MessageRejected:http://internal.amazon.com/"}]
    body = JSON.encode!(%{"message" => "Address not verified."})

    text = flash(AmazonSESV2, {:ok, 400, headers, body})
    assert text =~ "MessageRejected – Address not verified."
  end

  test "v2: an accepted request that cannot be read may have sent the message" do
    text = flash(AmazonSESV2, {:ok, 200, [], "{}"})
    assert text =~ "may have been sent"
  end
end
