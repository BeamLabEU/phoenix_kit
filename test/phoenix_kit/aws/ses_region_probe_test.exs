defmodule PhoenixKit.AWS.SESRegionProbeTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.SESRegionProbe
  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.HostDebugLog
  alias PhoenixKit.Test.SESCanned

  @secret "fake-secret-must-not-leak-0123456789"
  @keys KeyPair.new("AKIAFAKEFAKEFAKEFAKE", @secret)

  defp install(scenarios) do
    AwsHttpRecorder.install(fn request ->
      SESCanned.answer(request, fn region -> Map.get(scenarios, region, :production) end)
    end)
  end

  defp release_until_done(task, count) do
    receive do
      {:in_flight, pid} ->
        send(pid, :release)
        release_until_done(task, count + 1)
    after
      20 ->
        case Task.yield(task, 0) do
          {:ok, result} -> {result, count}
          nil -> release_until_done(task, count)
        end
    end
  end

  defp statuses(results), do: Map.new(results, &{&1.region, &1.status})

  describe "run/2" do
    test "gives every region its status, from the answers AWS gives" do
      install(%{
        "us-east-1" => :production,
        "eu-central-1" => :sandbox,
        "eu-north-1" => :paused,
        "ap-east-2" => :not_enabled,
        "af-south-1" => :denied,
        "me-south-1" => :server_error,
        "sa-east-1" => :old_policy_production,
        "ca-west-1" => :old_policy_sandbox,
        "il-central-1" => :old_policy_denied,
        "eu-west-3" => :under_review
      })

      assert {:ok, results} = SESRegionProbe.run(@keys)
      assert Enum.map(results, & &1.region) |> Enum.sort() == Enum.sort(SESRegions.codes())

      statuses = statuses(results)
      assert statuses["us-east-1"] == :production
      assert statuses["eu-central-1"] == :sandbox
      assert statuses["eu-north-1"] == :paused
      # Under review (PROBATION) still sends: production, not paused.
      assert statuses["eu-west-3"] == :production
      assert statuses["ap-east-2"] == :not_enabled
      assert statuses["af-south-1"] == :denied
      assert statuses["me-south-1"] == :no_answer
      # The fallback keeps the status, and says it was inferred.
      assert statuses["sa-east-1"] == :production
      assert statuses["ca-west-1"] == :sandbox
      assert statuses["il-central-1"] == :denied

      by_region = Map.new(results, &{&1.region, &1})
      assert by_region["us-east-1"].account.exact? == true
      assert by_region["us-east-1"].account.verified == ["example.com", "me@example.net"]
      assert by_region["sa-east-1"].account.exact? == false
      assert by_region["af-south-1"].account == nil
    end

    test "a region with no answer carries why: throttled, an AWS error code, or unreachable" do
      install(%{"eu-west-2" => :throttled, "me-south-1" => :server_error, "us-east-1" => :hang})

      assert {:ok, results} = SESRegionProbe.run(@keys, timeout: 300)
      by_region = Map.new(results, &{&1.region, &1})

      assert %{status: :no_answer, error: :throttled, account: nil} = by_region["eu-west-2"]
      assert %{status: :no_answer, error: :unreachable} = by_region["us-east-1"]
      assert %{status: :no_answer, error: error} = by_region["me-south-1"]
      assert error in [:unreachable, :unexpected_response]
      assert %{error: nil} = by_region["eu-central-1"]
    end

    test "production regions come first, the rest keep the list's order" do
      install(%{"sa-east-1" => :sandbox, "us-west-2" => :sandbox, "mx-central-1" => :production})

      assert {:ok, results} = SESRegionProbe.run(@keys)
      codes = Enum.map(results, & &1.region)
      production = for %{status: :production, region: region} <- results, do: region

      assert Enum.take(codes, length(production)) == production
      rest = Enum.drop(codes, length(production))
      assert rest == Enum.filter(SESRegions.codes(), &(&1 in rest))
    end

    test "a region that does not answer in time is no answer, the others are still read" do
      install(%{"eu-west-2" => :hang})

      assert {:ok, results} = SESRegionProbe.run(@keys, timeout: 200)

      statuses = statuses(results)
      assert statuses["eu-west-2"] == :no_answer
      assert statuses["us-east-1"] == :production
      assert length(results) == length(SESRegions.codes())
    end

    test "a key AWS rejects stops at STS: no region is asked" do
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} ->
        assert url =~ "://sts.us-east-1.amazonaws.com"

        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      assert {:error, :invalid_credentials} = SESRegionProbe.run(@keys)

      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      refute_received {:aws_http, _, _, _, _}
    end

    test "a rejected signature at STS is asked once more before the key is called bad" do
      bad_signature =
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>SignatureDoesNotMatch</Code><Message>x</Message></Error></ErrorResponse>"}

      sts_calls = :counters.new(1, [])

      # AWS answers a correct request with a rejected signature for a moment
      # after a wrong secret was tried: the first STS call fails, the second works.
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        if url =~ "://sts." and :counters.get(sts_calls, 1) == 0 do
          :counters.add(sts_calls, 1, 1)
          bad_signature
        else
          SESCanned.answer(request, fn _region -> :production end)
        end
      end)

      assert {:ok, results} = SESRegionProbe.run(@keys, signature_retry_ms: 0)
      assert length(results) == length(SESRegions.codes())
      assert :counters.get(sts_calls, 1) == 1
    end

    test "a signature rejected twice is a bad key, after exactly two STS calls" do
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} ->
        assert url =~ "://sts.us-east-1.amazonaws.com"

        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>SignatureDoesNotMatch</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      assert {:error, :invalid_credentials} = SESRegionProbe.run(@keys, signature_retry_ms: 0)

      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      refute_received {:aws_http, _, _, _, _}
    end

    test "an unknown key ID is not asked twice" do
      AwsHttpRecorder.install(fn _request ->
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      assert {:error, :invalid_credentials} = SESRegionProbe.run(@keys, signature_retry_ms: 0)

      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      refute_received {:aws_http, _, _, _, _}
    end

    test "STS failing for another reason is unavailable, not a verdict on the key" do
      AwsHttpRecorder.install(fn _request -> {500, "<Error/>"} end)
      assert {:error, :unavailable} = SESRegionProbe.run(@keys)
    end

    test "at most eight regions are in flight at once" do
      test_pid = self()

      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        # Hold every GetAccount until the test lets it go.
        if String.contains?(url, "/v2/email/account") do
          send(test_pid, {:in_flight, self()})

          receive do
            :release -> :ok
          end
        end

        SESCanned.answer(request, fn _region -> :production end)
      end)

      task = Task.async(fn -> SESRegionProbe.run(@keys) end)

      held =
        for _ <- 1..8 do
          assert_receive {:in_flight, pid}, 2_000
          pid
        end

      # The pool is full: a ninth region waits for a slot.
      refute_receive {:in_flight, _pid}, 150

      Enum.each(held, &send(&1, :release))
      {result, later} = release_until_done(task, 0)

      assert {:ok, results} = result
      assert length(results) == length(SESRegions.codes())
      assert later == length(SESRegions.codes()) - 8
    end

    test "a key of another partition is asked at that partition's STS endpoint" do
      Application.put_env(:phoenix_kit, :ses_extra_regions, [{"us-gov-west-1", "GovCloud"}])
      on_exit(fn -> Application.delete_env(:phoenix_kit, :ses_extra_regions) end)

      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        cond do
          url =~ "://sts.us-east-1.amazonaws.com" ->
            {403,
             "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>x</Message></Error></ErrorResponse>"}

          url =~ "://sts." ->
            # The GovCloud endpoint accepts the key the commercial one refused.
            {200, SESCanned.sts_body()}

          true ->
            SESCanned.answer(request, fn _region -> :production end)
        end
      end)

      assert {:ok, results} = SESRegionProbe.run(@keys)
      assert length(results) == length(SESRegions.codes())
      assert statuses(results)["us-gov-west-1"] == :production

      # The commercial endpoint was asked first, the GovCloud one second.
      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      assert_received {:aws_http, :post, "https://sts.us-gov-west-1.amazonaws.com" <> _, _, _}
    end

    test "a key refused in every partition the list touches is bad, and no region is asked" do
      Application.put_env(:phoenix_kit, :ses_extra_regions, [{"us-gov-west-1", "GovCloud"}])
      on_exit(fn -> Application.delete_env(:phoenix_kit, :ses_extra_regions) end)

      AwsHttpRecorder.install(fn _request ->
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      assert {:error, :invalid_credentials} = SESRegionProbe.run(@keys, signature_retry_ms: 0)

      assert_received {:aws_http, :post, "https://sts.us-east-1.amazonaws.com" <> _, _, _}
      assert_received {:aws_http, :post, "https://sts.us-gov-west-1.amazonaws.com" <> _, _, _}
      refute_received {:aws_http, _, _, _, _}
    end

    test "an expired key is refused, not reported as STS being unreachable" do
      AwsHttpRecorder.install(fn _request ->
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>ExpiredToken</Code><Message>x</Message></Error></ErrorResponse>"}
      end)

      assert {:error, :invalid_credentials} = SESRegionProbe.run(@keys, signature_retry_ms: 0)
    end

    test "nothing in the results, the log or an inspect holds the secret" do
      # One region's responder raises: that is the rescue path of
      # `SESAccount.request`, the one place a request (credentials included)
      # could reach a log line. The capture runs at debug, where that path
      # logs, and asserts the line is there before refuting the secret, so the
      # test fails if the capture ever goes empty.
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        if url =~ "email.eu-west-2.amazonaws.com" do
          raise "boom"
        else
          SESCanned.answer(request, fn _region -> :production end)
        end
      end)

      log =
        HostDebugLog.capture(fn ->
          assert {:ok, results} = SESRegionProbe.run(@keys)
          refute inspect(results) =~ @secret
          assert statuses(results)["eu-west-2"] == :no_answer
        end)

      assert log =~ "SES account check failed"
      refute log =~ @secret
    end
  end
end
