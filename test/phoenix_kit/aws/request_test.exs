defmodule PhoenixKit.AWS.RequestTest do
  # async: false -- some tests change `config :ex_aws`, which is global.
  use ExUnit.Case, async: false

  alias PhoenixKit.AWS.Request
  alias PhoenixKit.AWS.SESRegions
  alias PhoenixKit.Test.AwsHttpRecorder

  @secret "fake-secret-must-not-leak-0123456789"
  @credentials [access_key_id: "AKIAFAKEFAKEFAKEFAKE", secret_access_key: @secret]

  @host_prefix %{ses: "email", sqs: "sqs", sns: "sns", sts: "sts"}

  setup do
    settings = Application.get_all_env(:ex_aws)

    on_exit(fn ->
      for {key, _value} <- Application.get_all_env(:ex_aws),
          do: Application.delete_env(:ex_aws, key)

      for {key, value} <- settings, do: Application.put_env(:ex_aws, key, value)
    end)
  end

  # Tripwire: the first test pins gaps in ExAws 2.8.3's endpoint table, and
  # `Request` leans on `ExAws.Config.Defaults.host/2` raising a RuntimeError for
  # them. When ExAws closes the gaps these fail: delete them, or move them to
  # regions ExAws still lacks, and revisit `Request.ex_aws_host/2`.
  describe "the bug this module exists for" do
    test "ExAws alone cannot build a config for regions missing from its table" do
      assert_raise RuntimeError, ~r/ses not supported in region eu-central-2/, fn ->
        ExAws.Config.new(:ses, [{:region, "eu-central-2"} | @credentials])
      end

      assert_raise RuntimeError, ~r/sqs not supported in region ap-southeast-5/, fn ->
        ExAws.Config.new(:sqs, [{:region, "ap-southeast-5"} | @credentials])
      end

      # Naming the host does not help: the lookup comes first.
      assert_raise RuntimeError, ~r/not supported in region/, fn ->
        ExAws.Config.new(
          :ses,
          [{:region, "eu-central-2"}, {:host, "email.eu-central-2.amazonaws.com"} | @credentials]
        )
      end
    end

    test "Request.config/2 builds them" do
      config = Request.config(:ses, [{:region, "eu-central-2"} | @credentials])
      assert config.host == "email.eu-central-2.amazonaws.com"
      assert config.region == "eu-central-2"
    end
  end

  describe "config/2 for every SES region" do
    for region <- SESRegions.codes(), service <- [:ses, :sqs, :sns, :sts] do
      test "#{service} in #{region}: the regional host, signed for the region" do
        region = unquote(region)
        service = unquote(service)

        config = Request.config(service, [{:region, region} | @credentials])

        assert config.region == region
        assert config.scheme == "https://"
        assert config.port == 443
        assert config.host == "#{@host_prefix[service]}.#{region}.amazonaws.com"
      end
    end

    for region <- SESRegions.codes() do
      test "iam in #{region}: the global host, signed for us-east-1" do
        config = Request.config(:iam, [{:region, unquote(region)} | @credentials])

        assert config.host == "iam.amazonaws.com"
        assert config.region == "us-east-1"
      end
    end
  end

  describe "config/2 keeps what ExAws resolves itself" do
    test "the China partition keeps its own DNS suffix" do
      for service <- [:ses, :sqs, :sns, :sts] do
        config = Request.config(service, [{:region, "cn-north-1"} | @credentials])

        assert config.host == "#{@host_prefix[service]}.cn-north-1.amazonaws.com.cn"
        assert config.region == "cn-north-1"
      end
    end

    test "a region of a partition ExAws lacks gets that partition's DNS suffix" do
      for {region, suffix} <- [
            {"eusc-de-east-1", "amazonaws.eu"},
            {"us-iso-east-1", "c2s.ic.gov"},
            {"us-isob-east-1", "sc2s.sgov.gov"},
            {"us-isof-east-1", "csp.hci.ic.gov"},
            {"eu-isoe-west-1", "cloud.adc-e.uk"}
          ],
          service <- [:ses, :sqs, :sns, :sts] do
        config = Request.config(service, [{:region, region} | @credentials])

        assert config.host == "#{@host_prefix[service]}.#{region}.#{suffix}"
        assert config.region == region
      end
    end

    test "a region ExAws knows gets ExAws's own config" do
      opts = [{:region, "eu-central-1"} | @credentials]

      assert Request.config(:ses, opts) == ExAws.Config.new(:ses, opts)
    end

    test "an explicit host is applied" do
      config =
        Request.config(
          :ses,
          [{:region, "eu-central-1"}, {:host, "localhost"}, {:scheme, "http://"}, {:port, 4566}] ++
            @credentials
        )

      assert {config.host, config.scheme, config.port} == {"localhost", "http://", 4566}
    end

    test "an explicit host is applied for a region ExAws lacks, too" do
      config =
        Request.config(
          :ses,
          [{:region, "eu-central-2"}, {:host, "localhost"}] ++ @credentials
        )

      assert config.host == "localhost"
      assert config.region == "eu-central-2"
    end

    test "ExAws options survive the neutral-region path" do
      options = [
        http_opts: [recv_timeout: 1_234],
        json_codec: Jason,
        telemetry_event: [:phoenix_kit, :aws],
        scheme: "http://",
        port: 8080
      ]

      config = Request.config(:ses, [{:region, "eu-central-2"} | options] ++ @credentials)

      assert config.host == "email.eu-central-2.amazonaws.com"
      assert Map.take(config, Keyword.keys(options)) == Map.new(options)
    end

    test "settings of config :ex_aws survive the neutral-region path" do
      Application.put_env(:ex_aws, :http_opts, recv_timeout: 4_321)
      Application.put_env(:ex_aws, :json_codec, Jason)
      Application.put_env(:ex_aws, :telemetry_event, [:phoenix_kit, :aws])

      config = Request.config(:ses, [{:region, "eu-central-2"} | @credentials])

      assert config.http_opts == [recv_timeout: 4_321]
      assert config.json_codec == Jason
      assert config.telemetry_event == [:phoenix_kit, :aws]
      assert {config.scheme, config.port} == {"https://", 443}
    end

    # A region template names the real region's endpoint, not the neutral
    # region's: it was "email.us-east-1.example.test" signed for eu-central-2.
    test "a tuple host is filled in with the real region, from the app config or the options" do
      Application.put_env(:ex_aws, :ses, host: {"{region}", "email.{region}.example.test"})

      config = Request.config(:ses, [{:region, "eu-central-2"} | @credentials])

      assert config.host == "email.eu-central-2.example.test"
      assert config.region == "eu-central-2"

      Application.delete_env(:ex_aws, :ses)

      from_opts =
        Request.config(:sqs, [
          {:region, "ap-southeast-5"},
          {:host, {"$region", "sqs.$region.example.test"}} | @credentials
        ])

      assert from_opts.host == "sqs.ap-southeast-5.example.test"
      assert from_opts.region == "ap-southeast-5"
    end

    test "a tuple host is never filled in with a malformed region" do
      Application.put_env(:ex_aws, :ses, host: {"{region}", "email.{region}.example.test"})

      assert_raise ArgumentError, ~s("evil.example.com/x" is not an AWS region), fn ->
        Request.config(:ses, [{:region, "evil.example.com/x"} | @credentials])
      end
    end

    test "a map host is read at the real region" do
      Application.put_env(:ex_aws, :ses, host: %{"eu-central-2" => "email.example.test"})

      config = Request.config(:ses, [{:region, "eu-central-2"} | @credentials])

      assert config.host == "email.example.test"
      assert config.region == "eu-central-2"
    end

    test "a map host with no entry for the region is refused, naming the service only" do
      Application.put_env(:ex_aws, :ses, host: %{"eu-west-1" => "email.example.test"})

      error =
        assert_raise ArgumentError, fn ->
          Request.config(:ses, [{:region, "eu-central-2"} | @credentials])
        end

      assert error.message == "the map host of ses has no entry for the region"
    end

    test "other ExAws options pass through" do
      retries = [max_attempts: 2, base_backoff_in_ms: 10, max_backoff_in_ms: 1_000]
      config = Request.config(:ses, [region: "eu-central-2", retries: retries] ++ @credentials)

      assert config.retries == retries
    end
  end

  describe "region" do
    test "is read from config :ex_aws when the options do not name one" do
      Application.put_env(:ex_aws, :region, "eu-central-2")

      config = Request.config(:sqs, @credentials)

      assert config.region == "eu-central-2"
      assert config.host == "sqs.eu-central-2.amazonaws.com"
    end

    test "a service's own setting beats the common one" do
      Application.put_env(:ex_aws, :region, "eu-central-1")
      Application.put_env(:ex_aws, :sqs, region: "ap-southeast-5")

      assert Request.config(:sqs, @credentials).region == "ap-southeast-5"
      assert Request.config(:ses, @credentials).region == "eu-central-1"
    end

    test "app-level region does not change where IAM is signed" do
      Application.put_env(:ex_aws, :region, "eu-central-2")

      config = Request.config(:iam, @credentials)

      assert config.host == "iam.amazonaws.com"
      assert config.region == "us-east-1"
    end

    test "IAM has its own endpoint and signing region in GovCloud and China" do
      for {region, host, signing} <- [
            {"us-gov-west-1", "iam.us-gov.amazonaws.com", "us-gov-west-1"},
            {"us-gov-east-1", "iam.us-gov.amazonaws.com", "us-gov-west-1"},
            {"cn-north-1", "iam.cn-north-1.amazonaws.com.cn", "cn-north-1"},
            {"cn-northwest-1", "iam.cn-north-1.amazonaws.com.cn", "cn-north-1"}
          ] do
        config = Request.config(:iam, [{:region, region} | @credentials])

        assert {region, config.host, config.region} == {region, host, signing}
      end
    end

    test "IAM keeps a string host of config :ex_aws, :iam and refuses another kind" do
      Application.put_env(:ex_aws, :iam, host: "localhost", scheme: "http://", port: 4566)

      config = Request.config(:iam, @credentials)

      assert {config.host, config.scheme, config.port} == {"localhost", "http://", 4566}

      error =
        assert_raise ArgumentError, fn ->
          Request.config(:iam, [{:host, {"$region", "iam.$region.example.test"}} | @credentials])
        end

      assert error.message == "only a string host is supported for iam"
    end

    test "an invalid region's error names the region only, never the options" do
      error =
        assert_raise ArgumentError, fn ->
          Request.config(
            :ses,
            [
              {:region, "x.evil.com:8443#"},
              {:security_token, "fake-token-must-not-leak"} | @credentials
            ]
          )
        end

      assert error.message =~ "x.evil.com:8443#"
      refute error.message =~ @secret
      refute error.message =~ "AKIAFAKEFAKEFAKEFAKE"
      refute error.message =~ "fake-token-must-not-leak"
    end

    test "an unsupported service is refused without echoing the options" do
      error = assert_raise ArgumentError, fn -> Request.config(:s3, @credentials) end

      refute error.message =~ @secret
    end

    test "that is not shaped like a region never reaches a hostname" do
      for bad <- [
            "x.evil.com:8443#",
            "eu-central-2.evil.com/",
            "",
            "EU-CENTRAL-2",
            "a b-1",
            "eu-central-2\n"
          ] do
        for service <- [:ses, :sqs, :sns, :sts] do
          assert_raise ArgumentError, ~r/not an AWS region/, fn ->
            Request.config(service, [{:region, bad} | @credentials])
          end
        end
      end
    end
  end

  describe "credentials" do
    test "given ones are set exactly, a token only when given" do
      config = Request.config(:ses, [{:region, "eu-central-2"} | @credentials])

      assert config.access_key_id == "AKIAFAKEFAKEFAKEFAKE"
      assert config.secret_access_key == @secret
      refute Map.get(config, :security_token)

      with_token =
        Request.config(:ses, [{:region, "eu-central-2"}, {:security_token, "tok"} | @credentials])

      assert with_token.security_token == "tok"
    end

    test "an app-level session token does not follow explicit keys" do
      Application.put_env(:ex_aws, :security_token, "app-token")

      for {service, region} <- [ses: "eu-central-1", ses: "eu-central-2", iam: "eu-central-1"] do
        config = Request.config(service, [{:region, region} | @credentials])

        refute Map.has_key?(config, :security_token)
      end

      explicit =
        Request.config(:ses, [{:region, "eu-central-2"}, {:security_token, "tok"} | @credentials])

      assert explicit.security_token == "tok"
    end

    # ExAws's README prescribes this config for a host with an instance role.
    # ExAws resolves the token entry to the role's key id, secret and token and
    # merges all three over the caller's pair: the request was signed with the
    # role's temporary pair and no token, which AWS always refuses.
    test "explicit keys are the ones signed with on a host configured for an instance role" do
      expires = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()

      role =
        Jason.encode!(%{
          "AccessKeyId" => "ASIAROLEROLEROLEROLE",
          "SecretAccessKey" => "role-secret",
          "Token" => "role-session-token",
          "Expiration" => expires
        })

      AwsHttpRecorder.install(fn
        {:get, "http://169.254.169.254/latest/meta-data/iam/security-credentials/", _, _} ->
          {200, "the-role"}

        {:get, "http://169.254.169.254/latest/meta-data/iam/security-credentials/the-role", _, _} ->
          {200, role}

        _other ->
          {200, ""}
      end)

      # The role's credentials are cached by ExAws for the node: drop them.
      on_exit(fn ->
        Supervisor.terminate_child(ExAws.Supervisor, ExAws.Config.AuthCache)
        Supervisor.restart_child(ExAws.Supervisor, ExAws.Config.AuthCache)
      end)

      Application.put_env(:ex_aws, :access_key_id, [{:system, "PK_NO_SUCH_VAR"}, :instance_role])

      Application.put_env(:ex_aws, :secret_access_key, [
        {:system, "PK_NO_SUCH_VAR"},
        :instance_role
      ])

      Application.put_env(:ex_aws, :security_token, [{:system, "PK_NO_SUCH_VAR"}, :instance_role])

      for {service, region} <- [ses: "eu-west-1", ses: "eu-central-2", iam: "eu-west-1"] do
        config = Request.config(service, [{:region, region} | @credentials])

        assert config.access_key_id == "AKIAFAKEFAKEFAKEFAKE"
        assert config.secret_access_key == @secret
        refute Map.has_key?(config, :security_token)
      end

      # With no keys given the role is used, whole.
      ambient = Request.config(:ses, region: "eu-central-2")

      assert ambient.access_key_id == "ASIAROLEROLEROLEROLE"
      assert ambient.security_token == "role-session-token"
    end

    test "without explicit keys the app-level token stays with the app-level keys" do
      Application.put_env(:ex_aws, :access_key_id, "from-app-env")
      Application.put_env(:ex_aws, :secret_access_key, "secret-from-app-env")
      Application.put_env(:ex_aws, :security_token, "app-token")

      assert Request.config(:ses, region: "eu-central-2").security_token == "app-token"
    end

    test "none given: ExAws's own resolution is kept (no nil overrides)" do
      Application.put_env(:ex_aws, :access_key_id, "from-app-env")
      Application.put_env(:ex_aws, :secret_access_key, "secret-from-app-env")

      for region <- ["eu-central-1", "eu-central-2"] do
        config = Request.config(:ses, region: region)

        assert config.access_key_id == "from-app-env"
        assert config.secret_access_key == "secret-from-app-env"
      end

      # nil is "not given"
      config = Request.config(:ses, region: "eu-central-2", access_key_id: nil)

      assert config.access_key_id == "from-app-env"
    end

    test "a blank key is passed on, not replaced by the app's or the environment's" do
      Application.put_env(:ex_aws, :access_key_id, "from-app-env")
      Application.put_env(:ex_aws, :secret_access_key, "secret-from-app-env")

      for region <- ["eu-central-1", "eu-central-2"], service <- [:ses, :iam] do
        config =
          Request.config(service, region: region, access_key_id: "", secret_access_key: "")

        assert config.access_key_id == ""
        assert config.secret_access_key == ""
      end
    end
  end

  describe "request/2" do
    defp query(service) do
      %ExAws.Operation.Query{
        action: :get_send_quota,
        path: "/",
        params: %{"Action" => "GetSendQuota", "Version" => "2010-12-01"},
        service: service,
        parser: fn response, _action -> response end
      }
    end

    test "reaches the regional endpoint of a region ExAws lacks, signed for it" do
      AwsHttpRecorder.install()

      assert {:ok, %{status_code: 200}} =
               Request.request(query(:ses), [{:region, "eu-central-2"} | @credentials])

      assert_received {:aws_http, :post, url, headers, _body}
      assert url =~ "https://email.eu-central-2.amazonaws.com"

      {_, authorization} =
        Enum.find(headers, fn {name, _} -> String.downcase(name) == "authorization" end)

      assert authorization =~ "/eu-central-2/ses/aws4_request"
    end

    test "goes to the service the operation belongs to" do
      AwsHttpRecorder.install()

      assert {:ok, _} = Request.request(query(:sns), [{:region, "eu-central-2"} | @credentials])

      assert_received {:aws_http, :post, "https://sns.eu-central-2.amazonaws.com" <> _, _, _}
    end

    test "an operation of another service is refused, naming the service only" do
      AwsHttpRecorder.install()

      error =
        assert_raise ArgumentError, fn ->
          Request.request(query(:s3), [{:region, "eu-central-2"} | @credentials])
        end

      assert error.message =~ ":s3"
      refute error.message =~ @secret
      refute_received {:aws_http, _, _, _, _}
    end
  end
end
