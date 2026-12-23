defmodule PhoenixKit.AWS.SESAccountTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.SESAccount
  alias PhoenixKit.AWS.SESRegionProbe
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.HostDebugLog
  alias PhoenixKit.Test.SESCanned

  @secret "fake-secret-must-not-leak-0123456789"
  @keys KeyPair.new("AKIAFAKEFAKEFAKEFAKE", @secret)

  defp install(scenario) do
    AwsHttpRecorder.install(&SESCanned.answer(&1, fn _region -> scenario end))
  end

  defp requested_urls(acc \\ []) do
    receive do
      {:aws_http, _method, url, _headers, _body} -> requested_urls([url | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "get/2 with a key that may read the account" do
    test "a production account: quota, sending state and the verified identities only" do
      install(:production)

      assert {:ok, account} = SESAccount.get(@keys, "eu-central-2")

      assert account == %{
               production?: true,
               sending_enabled?: true,
               enforcement: "HEALTHY",
               max_24h: 50_000.0,
               max_rate: 14.0,
               sent_24h: 3.0,
               verified: ["example.com", "me@example.net"],
               verified_truncated?: false,
               verified_read?: true,
               exact?: true
             }

      assert requested_urls() == [
               "https://email.eu-central-2.amazonaws.com/v2/email/account",
               "https://email.eu-central-2.amazonaws.com/v2/email/identities?PageSize=1000"
             ]
    end

    test "a sandbox account" do
      install(:sandbox)

      assert {:ok, %{production?: false, max_24h: 200.0, max_rate: 1.0, exact?: true}} =
               SESAccount.get(@keys, "us-east-1")
    end

    test "a paused account says so" do
      install(:paused)
      assert {:ok, %{sending_enabled?: false, exact?: true}} = SESAccount.get(@keys, "us-east-1")
    end
  end

  describe "get/2 reads the identities page by page" do
    defp identity_page(names, next) do
      body = %{
        "EmailIdentities" =>
          Enum.map(names, &%{"IdentityName" => &1, "VerificationStatus" => "SUCCESS"})
      }

      JSON.encode!(if next, do: Map.put(body, "NextToken", next), else: body)
    end

    defp install_pages(pages) do
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        if String.contains?(url, "/v2/email/identities") do
          token =
            url |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.get("NextToken")

          {200, pages.(token)}
        else
          SESCanned.answer(request, fn _region -> :production end)
        end
      end)
    end

    test "follows NextToken to the last page, asking for the token it was given" do
      install_pages(fn
        nil -> identity_page(["a.example.com"], "token-1")
        "token-1" -> identity_page(["b.example.com"], "token-2")
        "token-2" -> identity_page(["c.example.com"], nil)
      end)

      assert {:ok, %{verified: ["a.example.com", "b.example.com", "c.example.com"]} = account} =
               SESAccount.get(@keys, "eu-west-1")

      assert account.verified_truncated? == false

      assert Enum.filter(requested_urls(), &String.contains?(&1, "identities")) == [
               "https://email.eu-west-1.amazonaws.com/v2/email/identities?PageSize=1000",
               "https://email.eu-west-1.amazonaws.com/v2/email/identities?NextToken=token-1&PageSize=1000",
               "https://email.eu-west-1.amazonaws.com/v2/email/identities?NextToken=token-2&PageSize=1000"
             ]
    end

    test "stops after five pages and says the list is cut" do
      install_pages(fn token ->
        n = if token, do: String.to_integer(token) + 1, else: 1
        identity_page(["page#{n}.example.com"], Integer.to_string(n))
      end)

      assert {:ok, account} = SESAccount.get(@keys, "eu-west-1")
      assert account.verified_truncated? == true
      assert length(account.verified) == 5
      assert Enum.count(requested_urls(), &String.contains?(&1, "identities")) == 5
    end

    test "a failure on a later page is the account's failure, not a short list" do
      AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
        cond do
          String.contains?(url, "NextToken=token-1") ->
            {500, ~s({"message":"boom"})}

          String.contains?(url, "/v2/email/identities") ->
            {200, identity_page(["a.example.com"], "token-1")}

          true ->
            SESCanned.answer(request, fn _region -> :production end)
        end
      end)

      assert {:error, _code} = SESAccount.get(@keys, "eu-west-1")
    end
  end

  describe "get/2 and the sending state" do
    test "a field AWS leaves out is not a pause; only an explicit false is" do
      body = fn extra ->
        JSON.encode!(
          Map.merge(
            %{
              "ProductionAccessEnabled" => true,
              "EnforcementStatus" => "HEALTHY",
              "SendQuota" => %{"Max24HourSend" => 50_000.0, "MaxSendRate" => 14.0}
            },
            extra
          )
        )
      end

      for {extra, expected} <- [
            {%{}, true},
            {%{"SendingEnabled" => true}, true},
            {%{"SendingEnabled" => false}, false}
          ] do
        AwsHttpRecorder.install(fn {_method, url, _headers, _body} = request ->
          if String.contains?(url, "/v2/email/account"),
            do: {200, body.(extra)},
            else: SESCanned.answer(request, fn _region -> :production end)
        end)

        assert {:ok, %{sending_enabled?: ^expected}} = SESAccount.get(@keys, "eu-west-1")
      end
    end
  end

  # The account was read, so its answer stands: falling back to the quota here
  # gave "production, probably" for an account AWS had shut down.
  describe "get/2 with a key that may read the account but not list identities" do
    test "keeps the account's exact answer, without the domains" do
      install(:no_identity_list)

      assert {:ok, account} = SESAccount.get(@keys, "eu-west-1")

      assert account == %{
               production?: true,
               sending_enabled?: true,
               enforcement: "HEALTHY",
               max_24h: 50_000.0,
               max_rate: 14.0,
               sent_24h: 3.0,
               verified: [],
               verified_truncated?: false,
               verified_read?: false,
               exact?: true
             }

      # The quota fallback is not asked.
      assert requested_urls() == [
               "https://email.eu-west-1.amazonaws.com/v2/email/account",
               "https://email.eu-west-1.amazonaws.com/v2/email/identities?PageSize=1000"
             ]
    end

    test "a shut-down account stays shut down" do
      install(:no_identity_list_shutdown)

      assert {:ok, %{enforcement: "SHUTDOWN", exact?: true} = account} =
               SESAccount.get(@keys, "eu-west-1")

      assert SESRegionProbe.status({:ok, account}) == :paused
    end
  end

  describe "get/2 with a key from before the two read actions" do
    test "falls back to the send quota and says the answer is a guess: production" do
      install(:old_policy_production)

      assert {:ok, account} = SESAccount.get(@keys, "ap-southeast-5")

      assert account == %{
               production?: true,
               sending_enabled?: nil,
               enforcement: nil,
               max_24h: 50_000.0,
               max_rate: 14.0,
               sent_24h: 3.0,
               verified: [],
               verified_truncated?: false,
               verified_read?: false,
               exact?: false
             }

      assert List.last(requested_urls()) == "https://email.ap-southeast-5.amazonaws.com/"
    end

    test "the sandbox is read from the shape of the quota: 200 a day, 1 a second" do
      install(:old_policy_sandbox)
      assert {:ok, %{production?: false, exact?: false}} = SESAccount.get(@keys, "us-east-1")
    end

    test "a key that may not read the quota either is denied" do
      install(:old_policy_denied)
      assert {:error, :access_denied} = SESAccount.get(@keys, "us-east-1")
    end
  end

  describe "get/2 failures are codes" do
    test "a region where AWS does not know the key" do
      install(:not_enabled)
      assert {:error, :invalid_token} = SESAccount.get(@keys, "ap-east-2")
    end

    test "a 403 that names no code is read from its sentence (the quota fallback is denied too)" do
      AwsHttpRecorder.install(fn _request ->
        {403,
         ~s({"message":"User: arn:aws:iam::1:user/x is not authorized to perform: ses:GetAccount"})}
      end)

      assert {:error, :access_denied} = SESAccount.get(@keys, "us-east-1")
    end

    test "a server error is no answer" do
      install(:server_error)
      assert {:error, :unreachable} = SESAccount.get(@keys, "us-east-1")
    end

    test "a region that is not one makes no request" do
      AwsHttpRecorder.install()
      assert {:error, :invalid_region} = SESAccount.get(@keys, "x.evil.com:8443#")
      assert requested_urls() == []
    end

    test "a body that is not an account is unexpected" do
      AwsHttpRecorder.install(fn _request -> {200, "{}"} end)
      assert {:error, :unexpected_response} = SESAccount.get(@keys, "us-east-1")
    end
  end

  test "neither the secret nor the key reaches a log, an error or an inspect" do
    # A responder that raises exercises the rescue path, the one place a
    # request (credentials included) could reach a log line; the capture runs
    # at debug, where that path logs, and asserts the line is there before
    # refuting the secret, so the test fails if the capture ever goes empty.
    AwsHttpRecorder.install(fn _request -> raise "boom" end)

    log =
      HostDebugLog.capture(fn ->
        assert {:error, :unreachable} = SESAccount.get(@keys, "us-east-1")
      end)

    assert log =~ "SES account check failed"
    refute log =~ @secret
    refute inspect(@keys) =~ @secret
    refute inspect(@keys) =~ "secret_access_key"
  end
end
