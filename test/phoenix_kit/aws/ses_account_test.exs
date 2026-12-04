defmodule PhoenixKit.AWS.SESAccountTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.SESAccount
  alias PhoenixKit.Test.AwsHttpRecorder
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
    install(:server_error)

    log =
      capture_log(fn ->
        assert {:error, :unreachable} = SESAccount.get(@keys, "us-east-1")
      end)

    refute log =~ @secret
    refute inspect(@keys) =~ @secret
    refute inspect(@keys) =~ "secret_access_key"
  end
end
