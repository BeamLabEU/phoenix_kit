defmodule PhoenixKit.AWS.SESv2Test do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.SESv2
  alias PhoenixKit.Test.AwsHttpRecorder

  @secret "fake-secret-must-not-leak-0123456789"
  @credentials [access_key_id: "AKIAFAKEFAKEFAKEFAKE", secret_access_key: @secret]

  for region <- ~w(eu-central-2 ap-southeast-5 il-central-1) do
    test "a configuration set is created through the SES endpoint of #{region}" do
      region = unquote(region)
      AwsHttpRecorder.install(fn _request -> {200, "{}"} end)

      assert {:ok, "set"} =
               SESv2.create_configuration_set("set", [{:region, region} | @credentials])

      assert_received {:aws_http, :post, url, _headers, _body}
      assert url == "https://email.#{region}.amazonaws.com/v2/email/configuration-sets"
    end

    test "an event destination is created through the SES endpoint of #{region}" do
      region = unquote(region)
      AwsHttpRecorder.install(fn _request -> {200, "{}"} end)

      assert :ok =
               SESv2.create_configuration_set_event_destination(
                 "set",
                 "destination",
                 "arn:aws:sns:#{region}:123456789012:topic",
                 [{:region, region} | @credentials]
               )

      assert_received {:aws_http, :post, url, _headers, _body}
      assert String.starts_with?(url, "https://email.#{region}.amazonaws.com/v2/email/")
    end
  end
end
