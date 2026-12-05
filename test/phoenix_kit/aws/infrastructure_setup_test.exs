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

  @queue ~s({"QueueUrl":"https://sqs.example.amazonaws.com/123456789012/q"})
  defp topic(region) do
    """
    <CreateTopicResponse xmlns="http://sns.amazonaws.com/doc/2010-03-31/">
      <CreateTopicResult><TopicArn>arn:aws:sns:#{region}:123456789012:t</TopicArn></CreateTopicResult>
    </CreateTopicResponse>
    """
  end

  @subscription """
  <SubscribeResponse xmlns="http://sns.amazonaws.com/doc/2010-03-31/">
    <SubscribeResult><SubscriptionArn>arn:aws:sns:x:123456789012:t:abc</SubscriptionArn></SubscribeResult>
  </SubscribeResponse>
  """

  # Every service the setup talks to answers just enough for the run to finish.
  defp answer({_method, url, _headers, body}) do
    body = IO.iodata_to_binary(body)
    [service, region | _] = url |> URI.parse() |> Map.fetch!(:host) |> String.split(".")

    case service do
      "sts" -> {200, @identity}
      "sqs" -> {200, if(body =~ "QueueName", do: @queue, else: "{}")}
      "sns" -> {200, if(body =~ "CreateTopic", do: topic(region), else: @subscription)}
      "email" -> {200, "{}"}
    end
  end

  # The `{service, region}` of each request, in the order they were made.
  defp requested do
    receive do
      {:aws_http, _method, url, _headers, _body} ->
        [service, region | _] = url |> URI.parse() |> Map.fetch!(:host) |> String.split(".")
        [{service, region} | requested()]
    after
      0 -> []
    end
  end

  for region <- ~w(eu-central-2 ap-southeast-5 il-central-1) do
    test "the whole setup in #{region} talks to every service there" do
      region = unquote(region)
      AwsHttpRecorder.install(&answer/1)

      # Surrounding whitespace is dropped before the region is used.
      assert {:ok, %{"aws_region" => ^region} = result} = run(" " <> region <> "\n")

      # The ARNs carry the trimmed region too.
      assert result["aws_sqs_queue_arn"] =~ ~r/^arn:aws:sqs:#{region}:123456789012:/
      assert result["aws_sns_topic_arn"] == "arn:aws:sns:#{region}:123456789012:t"

      assert requested() ==
               Enum.map(
                 ~w(sts sqs sqs sns sqs sqs sns email email),
                 &{&1, region}
               )
    end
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

  describe "credentials" do
    setup do
      saved = Application.get_env(:phoenix_kit, :aws)

      Application.put_env(:phoenix_kit, :aws,
        access_key_id: "AKIAAPPAPPAPPAPPAPPP",
        secret_access_key: "app-level-secret-must-not-be-used",
        region: "eu-central-2"
      )

      on_exit(fn ->
        if saved,
          do: Application.put_env(:phoenix_kit, :aws, saved),
          else: Application.delete_env(:phoenix_kit, :aws)
      end)
    end

    test "a blank key is refused, not replaced by the app's or the environment's" do
      AwsHttpRecorder.install(&answer/1)

      for {key_id, secret} <- [
            {"", @secret},
            {"   ", @secret},
            {"AKIAFAKEFAKEFAKEFAKE", ""},
            {"", ""}
          ] do
        assert {:error, "validation", reason} =
                 InfrastructureSetup.run(
                   project_name: "test",
                   region: "eu-central-2",
                   access_key_id: key_id,
                   secret_access_key: secret
                 )

        assert reason =~ "credentials not found"
        refute reason =~ @secret
      end

      refute_received {:aws_http, _, _, _, _}
    end

    test "keys named nowhere but the app's config are used" do
      AwsHttpRecorder.install(&answer/1)

      assert {:ok, %{"aws_region" => "eu-central-2"}} =
               InfrastructureSetup.run(project_name: "test", access_key_id: nil)

      assert_received {:aws_http, :post, "https://sts.eu-central-2.amazonaws.com" <> _, _, _}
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
