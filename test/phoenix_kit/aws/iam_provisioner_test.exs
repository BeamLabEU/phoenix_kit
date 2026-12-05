defmodule PhoenixKit.AWS.IamProvisionerTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.AWS.AdminCredentials
  alias PhoenixKit.AWS.IamPolicy
  alias PhoenixKit.AWS.IamProvisioner
  alias PhoenixKit.AWS.IssuedKey
  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.Test.AwsHttpRecorder
  alias PhoenixKit.Test.IamCanned

  @region "eu-north-1"
  @user "phoenixkit-ses-example-com-main"
  @opts [region: @region, user_name: @user]

  defp admin(token \\ nil) do
    %AdminCredentials{
      access_key_id: IamCanned.admin_key_id(),
      secret_access_key: IamCanned.admin_secret(),
      session_token: token
    }
  end

  defp install(overrides \\ %{}) do
    AwsHttpRecorder.install(fn request -> IamCanned.answer(request, overrides) end)
  end

  # Every request the recorder has seen, oldest first.
  defp requests(acc \\ []) do
    receive do
      {:aws_http, method, url, headers, body} ->
        requests([{method, url, headers, body} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp actions(requests), do: requests |> Enum.map(&IamCanned.action/1) |> Enum.reject(&is_nil/1)

  defp header(headers, name) do
    Enum.find_value(headers, fn {key, value} -> if String.downcase(key) == name, do: value end)
  end

  describe "provision/2: the partition" do
    # IAM and STS are asked in the commercial partition and the caller's ARN is
    # read as one of it: a region of another partition is refused before any call,
    # whether or not the host added it to the SES list.
    test "a GovCloud, China or other closed-partition region is refused with no request" do
      install()

      for region <- ~w(us-gov-west-1 cn-north-1 eusc-de-east-1 us-iso-east-1) do
        assert IamProvisioner.provision(admin(), region: region, user_name: @user) ==
                 {:error, :invalid_region}
      end

      assert requests() == []
    end
  end

  describe "provision/2: the steps" do
    test "a new user: identity, user with the tag, policy, key count, one key" do
      install()

      assert {:ok, %{key: key} = provisioned} = IamProvisioner.provision(admin(), @opts)

      assert provisioned.user_name == @user
      assert provisioned.user_created? == true
      assert provisioned.admin_user == "phoenixkit-setup-temp"

      assert key == %IssuedKey{
               access_key_id: IamCanned.new_key_id(),
               secret_access_key: IamCanned.new_secret()
             }

      requests = requests()

      assert actions(requests) ==
               ~w(GetCallerIdentity GetUser CreateUser PutUserPolicy ListAccessKeys CreateAccessKey)

      create_user = Enum.find(requests, &(IamCanned.action(&1) == "CreateUser"))
      params = IamCanned.params(create_user)
      assert params["UserName"] == @user
      assert params["Tags.member.1.Key"] == "created-by"
      assert params["Tags.member.1.Value"] == "phoenix_kit"

      create_key = Enum.find(requests, &(IamCanned.action(&1) == "CreateAccessKey"))
      assert IamCanned.params(create_key)["UserName"] == @user
    end

    test "the policy is the setup policy of the region, under the name the script uses" do
      install()
      {:ok, _} = IamProvisioner.provision(admin(), @opts)

      put = Enum.find(requests(), &(IamCanned.action(&1) == "PutUserPolicy"))
      params = IamCanned.params(put)

      assert params["PolicyName"] == "phoenixkit-ses-setup"
      assert params["PolicyDocument"] == IamPolicy.json(IamPolicy.setup(region: @region))
      assert params["PolicyDocument"] =~ "arn:aws:sqs:#{@region}:"
    end

    test "IAM is global: signed for us-east-1, sent to iam.amazonaws.com, whatever the region" do
      install()
      {:ok, _} = IamProvisioner.provision(admin(), region: "ap-southeast-5", user_name: @user)

      requests = requests()
      iam = Enum.filter(requests, fn {_m, url, _h, _b} -> url =~ "://iam." end)
      assert length(iam) == 5

      for {:post, url, headers, _body} <- iam do
        assert url =~ ~r{^https://iam\.amazonaws\.com}
        assert header(headers, "authorization") =~ "/us-east-1/iam/aws4_request"
      end

      sts = Enum.find(requests, fn {_m, url, _h, _b} -> url =~ "://sts." end)
      assert elem(sts, 1) =~ ~r{^https://sts\.us-east-1\.amazonaws\.com}
    end

    test "a user PhoenixKit made earlier is reused, not made again" do
      install(%{
        "GetUser" => {200, IamCanned.user_xml(@user)},
        "ListUserTags" =>
          {200, IamCanned.tags_xml([{"team", "mail"}, {"created-by", "phoenix_kit"}])}
      })

      assert {:ok, %{user_created?: false}} = IamProvisioner.provision(admin(), @opts)

      assert actions(requests()) ==
               ~w(GetCallerIdentity GetUser ListUserTags PutUserPolicy ListAccessKeys CreateAccessKey)
    end

    for {label, tags} <- [
          {"no tags", []},
          {"another created-by", [{"created-by", "terraform"}]},
          {"the value under another key", [{"owner", "phoenix_kit"}]}
        ] do
      test "someone else's user (#{label}) stops before anything is changed" do
        install(%{
          "GetUser" => {200, IamCanned.user_xml(@user)},
          "ListUserTags" => {200, IamCanned.tags_xml(unquote(Macro.escape(tags)))}
        })

        assert {:error, :foreign_user} = IamProvisioner.provision(admin(), @opts)

        assert actions(requests()) == ~w(GetCallerIdentity GetUser ListUserTags)
      end
    end

    test "two keys already: stops before a third is made" do
      install(%{"ListAccessKeys" => {200, IamCanned.keys_xml(2)}})

      assert {:error, :two_keys} = IamProvisioner.provision(admin(), @opts)

      assert List.last(actions(requests())) == "ListAccessKeys"
    end

    test "one key already is fine" do
      install(%{"ListAccessKeys" => {200, IamCanned.keys_xml(1)}})
      assert {:ok, _} = IamProvisioner.provision(admin(), @opts)
    end

    test "the root user's key is refused after one call" do
      install(%{
        "GetCallerIdentity" => {200, IamCanned.caller_xml("arn:aws:iam::123456789012:root")}
      })

      assert {:error, :root_key} = IamProvisioner.provision(admin(), @opts)

      assert actions(requests()) == ["GetCallerIdentity"]
    end

    test "the IAM user is read from an ARN with a path; a role session has none" do
      install(%{
        "GetCallerIdentity" =>
          {200, IamCanned.caller_xml("arn:aws:iam::123456789012:user/ops/team/temp-admin")}
      })

      assert {:ok, %{admin_user: "temp-admin"}} = IamProvisioner.provision(admin(), @opts)

      install(%{
        "GetCallerIdentity" =>
          {200, IamCanned.caller_xml("arn:aws:sts::123456789012:assumed-role/Admin/session")}
      })

      assert {:ok, %{admin_user: nil}} = IamProvisioner.provision(admin(), @opts)
    end

    test "a session token is sent as a header when there is one, and only then" do
      install()
      {:ok, _} = IamProvisioner.provision(admin(IamCanned.admin_token()), @opts)

      for {_m, _url, headers, _b} <- requests() do
        assert header(headers, "x-amz-security-token") == IamCanned.admin_token()
      end

      {:ok, _} = IamProvisioner.provision(admin(), @opts)

      for {_m, _url, headers, _b} <- requests() do
        assert header(headers, "x-amz-security-token") == nil
      end
    end
  end

  describe "provision/2: one attempt at CreateAccessKey" do
    test "a 500 is answered once and never repeated" do
      install(%{"CreateAccessKey" => {500, "<Error>boom</Error>"}})

      assert {:error, {:aws_error, "ServerError"}} = IamProvisioner.provision(admin(), @opts)

      attempts = Enum.count(actions(requests()), &(&1 == "CreateAccessKey"))
      assert attempts == 1
    end

    test "a connection that times out is not repeated either" do
      # What an HTTP client reports for a lost connection: ExAws's own retry logic
      # would repeat it up to the configured attempts (a raise would skip that logic).
      AwsHttpRecorder.install(fn request ->
        case IamCanned.action(request) do
          "CreateAccessKey" -> {:error, :timeout}
          _ -> IamCanned.answer(request)
        end
      end)

      assert {:error, :unreachable} = IamProvisioner.provision(admin(), @opts)
      assert Enum.count(actions(requests()), &(&1 == "CreateAccessKey")) == 1
    end

    test "a read is repeated on a lost connection, so the check above can tell the two apart" do
      AwsHttpRecorder.install(fn request ->
        case IamCanned.action(request) do
          "ListAccessKeys" -> {:error, :timeout}
          _ -> IamCanned.answer(request)
        end
      end)

      assert {:error, :unreachable} = IamProvisioner.provision(admin(), @opts)
      assert Enum.count(actions(requests()), &(&1 == "ListAccessKeys")) == 2
    end
  end

  describe "provision/2: errors are fixed codes" do
    for code <- ~w(InvalidClientTokenId SignatureDoesNotMatch ExpiredToken) do
      test "#{code} on the first call is an invalid admin key" do
        install(%{
          "GetCallerIdentity" => IamCanned.error(403, unquote(code), "details with a secret")
        })

        assert {:error, :invalid_admin_key} = IamProvisioner.provision(admin(), @opts)
        assert actions(requests()) == ["GetCallerIdentity"]
      end
    end

    for {action, label} <- [
          {"GetUser", "iam:GetUser"},
          {"CreateUser", "iam:CreateUser"},
          {"PutUserPolicy", "iam:PutUserPolicy"},
          {"ListAccessKeys", "iam:ListAccessKeys"},
          {"CreateAccessKey", "iam:CreateAccessKey"}
        ] do
      test "AccessDenied at #{action} names the action" do
        install(%{
          unquote(action) => IamCanned.error(403, "AccessDenied", "User: arn:... denied")
        })

        assert {:error, {:access_denied, unquote(label)}} =
                 IamProvisioner.provision(admin(), @opts)
      end
    end

    test "any other code is passed on as a code, never as a message" do
      install(%{
        "PutUserPolicy" => IamCanned.error(409, "LimitExceeded", "Cannot exceed quota")
      })

      assert {:error, {:aws_error, "LimitExceeded"}} = IamProvisioner.provision(admin(), @opts)
    end

    test "a body without a code is a plain HttpError, nothing of it is kept" do
      install(%{"PutUserPolicy" => {400, "<html>secret #{IamCanned.admin_secret()}</html>"}})

      assert {:error, {:aws_error, "HttpError"}} = IamProvisioner.provision(admin(), @opts)
    end

    test "a key answer that lacks the secret is an unexpected response, not a half key" do
      install(%{
        "CreateAccessKey" =>
          {200,
           "<CreateAccessKeyResponse><AccessKeyId>AKIAX</AccessKeyId></CreateAccessKeyResponse>"}
      })

      assert {:error, {:aws_error, "UnexpectedResponse"}} =
               IamProvisioner.provision(admin(), @opts)
    end

    test "refuses what it cannot use before any request is made" do
      install()

      assert {:error, :invalid_region} =
               IamProvisioner.provision(admin(), region: "nowhere", user_name: @user)

      assert {:error, :invalid_user_name} =
               IamProvisioner.provision(admin(), region: @region, user_name: "bad name!")

      blank = %AdminCredentials{access_key_id: "", secret_access_key: ""}
      assert {:error, :invalid_admin_key} = IamProvisioner.provision(blank, @opts)

      assert requests() == []
    end
  end

  describe "provision/2 and delete_admin_key/1 are total, and say nothing" do
    test "a crash inside the HTTP client is {:error, :unexpected}, with no secret in the log" do
      # The hostile case: the exception text itself holds the headers (the
      # signature and the session token) and the body.
      AwsHttpRecorder.install(fn {_method, _url, headers, body} = request ->
        if IamCanned.action(request) == "CreateAccessKey",
          do: raise("failed #{inspect(headers)} #{body} #{IamCanned.admin_secret()}"),
          else: IamCanned.answer(request)
      end)

      log =
        capture_log(fn ->
          assert {:error, :unexpected} =
                   IamProvisioner.provision(admin(IamCanned.admin_token()), @opts)
        end)

      refute_secret(log)
      refute log =~ "AWS4-HMAC-SHA256"
    end

    test "an exit and a throw are caught too" do
      for crash <- [fn -> exit(:boom) end, fn -> throw(:boom) end] do
        AwsHttpRecorder.install(fn request ->
          if IamCanned.action(request) in ["GetUser", "DeleteAccessKey"],
            do: crash.(),
            else: IamCanned.answer(request)
        end)

        assert {:error, :unexpected} = IamProvisioner.provision(admin(), @opts)
        assert {:error, :admin_key_not_deleted} = IamProvisioner.delete_admin_key(admin())
      end
    end

    test "results and errors print without any secret" do
      install()
      {:ok, provisioned} = IamProvisioner.provision(admin(IamCanned.admin_token()), @opts)

      refute_secret(inspect(provisioned))
      refute_secret(inspect(admin(IamCanned.admin_token())))
      assert inspect(admin()) =~ IamCanned.admin_key_id()
      assert inspect(provisioned) =~ IamCanned.new_key_id()
    end

    test "a crash report of a task holding the structs prints no secret" do
      # `Last message` and the task's arguments print through `inspect`: the
      # structs are what keeps the secrets out of them.
      install()
      {:ok, provisioned} = IamProvisioner.provision(admin(IamCanned.admin_token()), @opts)
      admin = admin(IamCanned.admin_token())

      log =
        capture_log(fn ->
          Process.flag(:trap_exit, true)

          {:ok, pid} =
            Task.start_link(fn ->
              send(self(), {:result, provisioned, admin})
              raise "task failed with #{inspect({provisioned, admin})}"
            end)

          receive do
            {:EXIT, ^pid, _reason} -> :ok
          after
            2_000 -> flunk("the task did not stop")
          end
        end)

      assert log =~ "task failed"
      refute_secret(log)
    end
  end

  describe "ExAws's request log" do
    test "stays off for these calls, even when the host turned it on" do
      # `debug_requests: true` makes ExAws log every request's headers (the session
      # token is one) and body at debug level.
      previous = Application.fetch_env(:ex_aws, :debug_requests)
      Application.put_env(:ex_aws, :debug_requests, true)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:ex_aws, :debug_requests, value)
          :error -> Application.delete_env(:ex_aws, :debug_requests)
        end
      end)

      install()
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      log =
        capture_log([level: :debug], fn ->
          assert {:ok, _} = IamProvisioner.provision(admin(IamCanned.admin_token()), @opts)
          assert :ok = IamProvisioner.delete_admin_key(admin(IamCanned.admin_token()))
        end)

      refute log =~ "ExAws:"
      refute_secret(log)
    end
  end

  describe "private telemetry" do
    test "the requests go out under a private event, and ExAws's default one stays silent" do
      parent = self()
      handler = "iam-provisioner-test-#{System.unique_integer([:positive])}"

      :telemetry.attach_many(
        handler,
        [[:ex_aws, :request, :stop], IamProvisioner.telemetry_event() ++ [:stop]],
        fn event, _measurements, metadata, _config -> send(parent, {:event, event, metadata}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
      install()

      {:ok, _} = IamProvisioner.provision(admin(), @opts)

      assert IamProvisioner.telemetry_event() == [:phoenix_kit, :aws, :iam, :request]
      assert_received {:event, [:phoenix_kit, :aws, :iam, :request, :stop], _}
      refute_received {:event, [:ex_aws, :request, :stop], _}
    end
  end

  describe "delete_admin_key/1" do
    test "deletes the key that signs the request, naming no user" do
      install()

      assert :ok = IamProvisioner.delete_admin_key(admin())

      [request] = requests()
      assert IamCanned.action(request) == "DeleteAccessKey"
      params = IamCanned.params(request)
      assert params["AccessKeyId"] == IamCanned.admin_key_id()
      refute Map.has_key?(params, "UserName")

      {_method, _url, headers, _body} = request
      assert header(headers, "authorization") =~ "Credential=#{IamCanned.admin_key_id()}/"
    end

    test "a failure is :admin_key_not_deleted, once" do
      install(%{"DeleteAccessKey" => {500, "<Error>boom</Error>"}})

      assert {:error, :admin_key_not_deleted} = IamProvisioner.delete_admin_key(admin())
      assert actions(requests()) == ["DeleteAccessKey"]
    end

    test "an answer that says no is :admin_key_not_deleted" do
      install(%{"DeleteAccessKey" => IamCanned.error(403, "AccessDenied", "no")})

      assert {:error, :admin_key_not_deleted} = IamProvisioner.delete_admin_key(admin())
    end
  end

  describe "await_key/3" do
    @keys KeyPair.new(IamCanned.new_key_id(), IamCanned.new_secret())

    test "ready as soon as SES answers" do
      install()
      assert :ready = IamProvisioner.await_key(@keys, @region)
    end

    test "asks again while AWS does not know the key yet" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      AwsHttpRecorder.install(fn request ->
        case IamCanned.action(request) do
          nil ->
            if Agent.get_and_update(counter, &{&1, &1 + 1}) < 2,
              do:
                {403, ~s({"message":"bad"}),
                 [{"x-amzn-ErrorType", "UnrecognizedClientException"}]},
              else: IamCanned.answer(request)

          _ ->
            IamCanned.answer(request)
        end
      end)

      assert :ready = IamProvisioner.await_key(@keys, @region, delays: [0, 0, 0, 0])
    end

    test "gives up when the delays run out" do
      AwsHttpRecorder.install(fn _request ->
        {403, ~s({"message":"bad"}), [{"x-amzn-ErrorType", "UnrecognizedClientException"}]}
      end)

      assert :not_ready = IamProvisioner.await_key(@keys, @region, delays: [0, 0])
    end

    test "waits the delays it is given and no more" do
      AwsHttpRecorder.install(fn _request ->
        {403, ~s({"message":"bad"}), [{"x-amzn-ErrorType", "UnrecognizedClientException"}]}
      end)

      {microseconds, :not_ready} =
        :timer.tc(fn -> IamProvisioner.await_key(@keys, @region, delays: [30, 30]) end)

      assert microseconds >= 60_000
    end
  end

  describe "a transport error never carries the answer" do
    # hackney 4 answers `{:error, {:closed, partial_body}}` when the server cuts a
    # body short; ExAws logs that reason at warning level, whatever the options say.
    defp cut_short(action) do
      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == action,
          do: {:error, {:closed, IamCanned.new_key_xml()}},
          else: IamCanned.answer(request)
      end)
    end

    defp watch_telemetry do
      parent = self()
      handler = "iam-provisioner-sanitize-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        IamProvisioner.telemetry_event() ++ [:stop],
        fn _event, _measurements, metadata, _config -> send(parent, {:telemetry, metadata}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
    end

    defp telemetry_metadata(acc \\ []) do
      receive do
        {:telemetry, metadata} -> telemetry_metadata([metadata | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    test "a CreateAccessKey answer cut short leaves the new secret out of the log and the event" do
      cut_short("CreateAccessKey")
      watch_telemetry()

      log =
        capture_log([level: :warning], fn ->
          assert {:error, :unreachable} = IamProvisioner.provision(admin(), @opts)
        end)

      refute_secret(log)
      refute_secret(inspect(telemetry_metadata(), limit: :infinity, printable_limit: :infinity))
      assert Enum.count(actions(requests()), &(&1 == "CreateAccessKey")) == 1
    end

    test "the same for a read, and for the admin key's own deletion" do
      cut_short("ListAccessKeys")

      log =
        capture_log([level: :warning], fn ->
          assert {:error, :unreachable} = IamProvisioner.provision(admin(), @opts)
        end)

      refute_secret(log)

      cut_short("DeleteAccessKey")

      log =
        capture_log([level: :warning], fn ->
          assert {:error, :admin_key_not_deleted} = IamProvisioner.delete_admin_key(admin())
        end)

      refute_secret(log)
    end

    test "a plain reason such as a timeout is still logged and still means unreachable" do
      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "CreateAccessKey",
          do: {:error, :timeout},
          else: IamCanned.answer(request)
      end)

      log =
        capture_log([level: :warning], fn ->
          assert {:error, :unreachable} = IamProvisioner.provision(admin(), @opts)
        end)

      assert log =~ ":timeout"
    end
  end

  describe "PhoenixKit.AWS.SanitizingHttpClient" do
    alias PhoenixKit.AWS.SanitizingHttpClient

    test "passes an answer on as the configured client gave it" do
      install()

      assert {:ok, %{status_code: 200}} =
               SanitizingHttpClient.request(:post, "https://iam.amazonaws.com/", "", [], [])

      assert_received {:aws_http, :post, "https://iam.amazonaws.com/", [], ""}
    end

    test "rebuilds the error: a client's extra keys do not come through" do
      install_client(PhoenixKit.AWS.IamProvisionerTest.ExtraKeysClient)

      assert {:error, error} =
               SanitizingHttpClient.request(:post, "https://iam.amazonaws.com/", "", [], [])

      assert error == %{reason: :timeout}
    end

    test "uses the client given as :delegate, and never itself" do
      install()

      assert {:ok, %{status_code: 200}} =
               SanitizingHttpClient.request(:post, "https://iam.amazonaws.com/", "", [],
                 delegate: AwsHttpRecorder
               )

      # A host that named this module as the client: the application's own client
      # (here the recorder) is used instead of a loop.
      assert {:ok, %{status_code: 200}} =
               SanitizingHttpClient.request(:post, "https://iam.amazonaws.com/", "", [],
                 delegate: SanitizingHttpClient
               )
    end

    test "the client set for the service wins over the global one" do
      previous =
        for key <- [:iam, :sts], into: %{}, do: {key, Application.fetch_env(:ex_aws, key)}

      on_exit(fn ->
        for {key, value} <- previous do
          case value do
            {:ok, v} -> Application.put_env(:ex_aws, key, v)
            :error -> Application.delete_env(:ex_aws, key)
          end
        end
      end)

      # `install/1` restores the global client afterwards; this one is broken on purpose.
      install()
      install_client(PhoenixKit.AWS.IamProvisionerTest.BrokenClient)
      Application.put_env(:ex_aws, :iam, http_client: AwsHttpRecorder)
      Application.put_env(:ex_aws, :sts, http_client: AwsHttpRecorder)

      assert {:ok, %{key: _}} = IamProvisioner.provision(admin(), @opts)
    end

    # The client lookup must not depend on the region: ExAws resolves a region it does
    # not list (eu-south-2, ap-southeast-5 ...) by raising, and a raise here is
    # {:error, :unexpected} for every run.
    for {label, key} <- [{"common", nil}, {"STS", :sts}] do
      test "a #{label} region ExAws does not list does not stop the run" do
        key = unquote(key)
        env_key = key || :region
        previous = Application.fetch_env(:ex_aws, env_key)
        install()

        value = if key, do: [region: "ap-southeast-5"], else: "eu-south-2"

        Application.put_env(:ex_aws, env_key, value)

        on_exit(fn ->
          case previous do
            {:ok, v} -> Application.put_env(:ex_aws, env_key, v)
            :error -> Application.delete_env(:ex_aws, env_key)
          end
        end)

        assert {:ok, %{key: _}} = IamProvisioner.provision(admin(), @opts)
      end
    end

    test "keeps an atom reason and replaces any other" do
      for {reason, kept} <- [
            {:timeout, :timeout},
            {:econnrefused, :econnrefused},
            {{:closed, "partial body"}, :transport_error},
            {{:tls_alert, {:handshake_failure, "text"}}, :transport_error},
            {"a string", :transport_error},
            {%{body: "x"}, :transport_error}
          ] do
        AwsHttpRecorder.install(fn _request -> {:error, reason} end)

        assert {:error, %{reason: ^kept}} =
                 SanitizingHttpClient.request(:post, "https://iam.amazonaws.com/", "", [], [])
      end
    end
  end

  describe "provision/2: a user made a moment ago" do
    defp put_policy_answers(first) do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      AwsHttpRecorder.install(fn request ->
        if IamCanned.action(request) == "PutUserPolicy",
          do: first.(Agent.get_and_update(counter, &{&1, &1 + 1})),
          else: IamCanned.answer(request)
      end)
    end

    @no_such_user IamCanned.error(404, "NoSuchEntity", "The user cannot be found.")

    test "PutUserPolicy answering NoSuchEntity is asked again" do
      put_policy_answers(fn
        0 -> @no_such_user
        1 -> @no_such_user
        _ -> {200, IamCanned.empty_xml("PutUserPolicy")}
      end)

      assert {:ok, _} = IamProvisioner.provision(admin(), @opts ++ [policy_retry_delay: 0])

      assert Enum.count(actions(requests()), &(&1 == "PutUserPolicy")) == 3
    end

    test "it gives up after two more tries, with the code" do
      put_policy_answers(fn _ -> @no_such_user end)

      assert {:error, {:aws_error, "NoSuchEntity"}} =
               IamProvisioner.provision(admin(), @opts ++ [policy_retry_delay: 0])

      calls = actions(requests())
      assert Enum.count(calls, &(&1 == "PutUserPolicy")) == 3
      refute "CreateAccessKey" in calls
    end

    test "a user that was already there is not waited for" do
      install(%{
        "GetUser" => {200, IamCanned.user_xml(@user)},
        "PutUserPolicy" => @no_such_user
      })

      assert {:error, {:aws_error, "NoSuchEntity"}} =
               IamProvisioner.provision(admin(), @opts ++ [policy_retry_delay: 0])

      assert Enum.count(actions(requests()), &(&1 == "PutUserPolicy")) == 1
    end

    test "another error is not repeated" do
      install(%{"PutUserPolicy" => IamCanned.error(403, "AccessDenied", "no")})

      assert {:error, {:access_denied, "iam:PutUserPolicy"}} =
               IamProvisioner.provision(admin(), @opts ++ [policy_retry_delay: 0])

      assert Enum.count(actions(requests()), &(&1 == "PutUserPolicy")) == 1
    end
  end

  describe "delete_issued_key/3" do
    test "deletes the key of the user with the admin key, once" do
      install()
      key = %IssuedKey{access_key_id: IamCanned.new_key_id(), secret_access_key: "unused"}

      assert :ok = IamProvisioner.delete_issued_key(admin(), key, @user)

      [request] = requests()
      params = IamCanned.params(request)
      assert IamCanned.action(request) == "DeleteAccessKey"
      assert params["UserName"] == @user
      assert params["AccessKeyId"] == IamCanned.new_key_id()

      {_method, _url, headers, _body} = request
      assert header(headers, "authorization") =~ "Credential=#{IamCanned.admin_key_id()}/"
    end

    test "a failure is :key_not_deleted and is not repeated" do
      install(%{"DeleteAccessKey" => {500, "<Error>boom</Error>"}})
      key = %IssuedKey{access_key_id: IamCanned.new_key_id(), secret_access_key: "unused"}

      assert {:error, :key_not_deleted} = IamProvisioner.delete_issued_key(admin(), key, @user)
      assert actions(requests()) == ["DeleteAccessKey"]
    end
  end

  # Sets the global ExAws client for the test and puts the previous one back at its end.
  defp install_client(client) do
    previous = Application.fetch_env(:ex_aws, :http_client)
    Application.put_env(:ex_aws, :http_client, client)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ex_aws, :http_client, value)
        :error -> Application.delete_env(:ex_aws, :http_client)
      end
    end)
  end

  defp refute_secret(text) do
    for secret <- IamCanned.secrets(), do: refute(text =~ secret, "a secret is in the text")
  end
end

defmodule PhoenixKit.AWS.IamProvisionerTest.ExtraKeysClient do
  @moduledoc false
  @behaviour ExAws.Request.HttpClient

  @impl true
  def request(_method, _url, _body, _headers, _http_opts),
    do: {:error, %{reason: :timeout, response: "a body that must not travel"}}
end

defmodule PhoenixKit.AWS.IamProvisionerTest.BrokenClient do
  @moduledoc false
  @behaviour ExAws.Request.HttpClient

  @impl true
  def request(_method, _url, _body, _headers, _http_opts), do: raise("the global client")
end
