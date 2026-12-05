defmodule PhoenixKit.AWS.CredentialsVerifierTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.CredentialsVerifier
  alias PhoenixKit.Test.AwsHttpRecorder

  @access_key "AKIAFAKEFAKEFAKEFAKE"
  @secret "fake-secret-must-not-leak-0123456789"

  @denied """
  <ErrorResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
    <Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>no</Message></Error>
  </ErrorResponse>
  """

  for region <- ~w(eu-central-2 ap-southeast-5 il-central-1) do
    test "STS is asked in #{region}, not refused by ExAws's endpoint table" do
      region = unquote(region)
      AwsHttpRecorder.install(fn _request -> {403, @denied} end)

      # Whatever AWS answers, the request got as far as AWS.
      assert {:error, kind, _} =
               CredentialsVerifier.verify_credentials(@access_key, @secret, region)

      refute kind == :configuration_error

      assert_received {:aws_http, :post, url, _headers, _body}
      assert String.starts_with?(url, "https://sts.#{region}.amazonaws.com")
    end
  end

  test "a region that is not shaped like one is a configuration error, with no request" do
    AwsHttpRecorder.install()

    assert {:error, :configuration_error, _} =
             CredentialsVerifier.verify_credentials(@access_key, @secret, "x.evil.com:8443#")

    refute_received {:aws_http, _, _, _, _}
  end

  test "the configuration error for a bad region does not carry the credentials" do
    AwsHttpRecorder.install()

    assert {:error, :configuration_error, message} =
             CredentialsVerifier.verify_credentials(@access_key, @secret, "x.evil.com:8443#")

    refute message =~ @secret
    refute message =~ @access_key

    # Said once, as a sentence: it used to be an inspected exception inside an
    # inspected string.
    assert message ==
             ~s(Failed to create AWS configuration: "x.evil.com:8443#" is not an AWS region)
  end
end
