defmodule PhoenixKit.AWS.InfrastructureSetupTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.InfrastructureSetup
  alias PhoenixKit.Test.AwsHttpRecorder

  @identity """
  <GetCallerIdentityResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/">
    <GetCallerIdentityResult>
      <Arn>arn:aws:iam::123456789012:user/setup</Arn>
      <UserId>AIDATESTTESTTESTTEST</UserId>
      <Account>123456789012</Account>
    </GetCallerIdentityResult>
  </GetCallerIdentityResponse>
  """

  @secret "fake-secret-must-not-leak-0123456789"

  defp run(region) do
    InfrastructureSetup.run(
      project_name: "test",
      region: region,
      access_key_id: "AKIAFAKEFAKEFAKEFAKE",
      secret_access_key: @secret
    )
  end

  for region <- ~w(eu-central-2 ap-southeast-5) do
    test "setup in #{region} reaches STS and then SQS there, not ExAws's refusal" do
      region = unquote(region)

      AwsHttpRecorder.install(fn
        {_method, "https://sts." <> _, _headers, _body} -> {200, @identity}
        _other -> {400, ~s({"__type":"AccessDenied","message":"stop here"})}
      end)

      assert {:error, "create_dlq", reason} = run(region)
      refute reason =~ "not supported in region"

      assert_received {:aws_http, :post, "https://sts." <> sts_rest, _, _}
      assert String.starts_with?(sts_rest, "#{region}.amazonaws.com")
      assert_received {:aws_http, :post, "https://sqs." <> sqs_rest, _, _}
      assert String.starts_with?(sqs_rest, "#{region}.amazonaws.com")
    end
  end

  test "a region that is not shaped like one stops the setup before any request" do
    AwsHttpRecorder.install()

    assert {:error, "validation", reason} = run("x.evil.com:8443#")
    assert reason =~ "region"
    refute reason =~ @secret
    refute reason =~ "AKIAFAKEFAKEFAKEFAKE"
    refute_received {:aws_http, _, _, _, _}
  end
end
