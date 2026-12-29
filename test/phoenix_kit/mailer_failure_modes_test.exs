defmodule PhoenixKit.MailerFailureModesTest.RaisingApiClient do
  @moduledoc false
  # An HTTP client whose post raises with a "secret" in its message, the way
  # an adapter's own config check does (its ArgumentError carries the whole
  # config, keys included).
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, _email), do: raise("boom secret=SUPERSECRET")
end

defmodule PhoenixKit.MailerFailureModesTest.ExitingApiClient do
  @moduledoc false
  # An HTTP client whose post exits, the way a call into a dead pool or an
  # adapter process that went away does.
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, _email), do: exit(:boom)
end

defmodule PhoenixKit.MailerFailureModesTest.AnsweringApiClient do
  @moduledoc false
  # Answers an error built from the message, the way an adapter that rescues its
  # own crash does: the exception it hands back holds what it was working on.
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, email), do: {:error, Process.get(:answer).(email)}
end

defmodule PhoenixKit.MailerFailureModesTest.ClauselessApiClient do
  @moduledoc false
  # Fails with no matching clause: the stacktrace frame then carries the
  # arguments, the request headers with the key and the message among them.
  @behaviour Swoosh.ApiClient

  @impl true
  def post(url, headers, body, email), do: accept(url, headers, body, email)

  def accept(:never, _headers, _body, _email), do: :ok
end

defmodule PhoenixKit.MailerFailureModesTest.ClauselessInterceptProvider do
  @moduledoc false
  # Tracking that fails with no matching clause, the whole message among the
  # arguments of the frame.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, opts), do: accept(email, opts)
  def accept(:never, _opts), do: :ok
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.ThrowingApiClient do
  @moduledoc false
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, _email), do: throw({:refused, "THROWN-SECRET"})
end

defmodule PhoenixKit.MailerFailureModesTest.ThrowingInterceptProvider do
  @moduledoc false
  # Tracking whose interceptor throws before anything is handed to a relay.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(_email, _opts), do: throw("THROWN-SECRET")
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.ThrowingAfterSendProvider do
  @moduledoc false
  # Tracking that throws once the relay has answered.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, _opts), do: email
  @impl true
  def handle_after_send(_email, _result), do: throw("THROWN-SECRET")
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.ExitingInterceptProvider do
  @moduledoc false
  # Tracking whose interceptor exits before anything is handed to a relay.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(_email, _opts), do: exit(:boom)
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.NilCallingApiClient do
  @moduledoc false
  # A client whose own code calls a function on nil: the same exception as a
  # switched-off Swoosh client, while Swoosh's client is in fact configured.
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, _email) do
    client = Process.get(:no_such_client)
    client.post("u", [], "", nil)
  end
end

defmodule PhoenixKit.MailerFailureModesTest.OkApiClient do
  @moduledoc false
  @behaviour Swoosh.ApiClient

  @impl true
  def post(_url, _headers, _body, _email) do
    send(self(), :api_client_posted)
    {:ok, 201, [], JSON.encode!(%{"messageId" => "test-message-id"})}
  end
end

defmodule PhoenixKit.MailerFailureModesTest.RaisingAfterSendProvider do
  @moduledoc false
  # Tracking that raises once the relay has answered.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, _opts), do: email
  @impl true
  def handle_after_send(_email, _result), do: raise("tracking blew up")
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.RaisingInterceptProvider do
  @moduledoc false
  # Tracking whose interceptor raises before anything is handed to a relay.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(_email, _opts), do: raise("interceptor blew up")
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.RaisingEnqueueProvider do
  @moduledoc false
  # A queue whose offer raises: the queue may already hold the message.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, _opts), do: email
  @impl true
  def maybe_enqueue(_email, _opts), do: raise("queue blew up")
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.OddEnqueueProvider do
  @moduledoc false
  # A queue that answers outside its contract, with the message it was offered
  # in the answer.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, _opts), do: email
  @impl true
  def maybe_enqueue(email, _opts), do: {:error, %{rejected: email.text_body}}
  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest.RecordingProvider do
  @moduledoc false
  # Tracking that reports the opts it was handed.
  @behaviour PhoenixKit.Email.Provider

  @impl true
  def intercept_before_send(email, opts) do
    send(self(), {:intercepted_opts, opts})
    email
  end

  @impl true
  def handle_after_send(_email, _result), do: :ok
  @impl true
  def get_aws_region, do: ""
  @impl true
  def get_aws_access_key, do: ""
  @impl true
  def get_aws_secret_key, do: ""
  @impl true
  def aws_configured?, do: false
  @impl true
  def send_test_tracking_email(_recipient_email, _user_uuid), do: {:error, :not_supported}
  @impl true
  def adapter_to_provider_name(_adapter, default), do: default
end

defmodule PhoenixKit.MailerFailureModesTest do
  @moduledoc """
  The ways a send used to raise into its caller, or go out with a sender the
  settings page said it would not use: phx.new's `config :swoosh, :api_client,
  false`, an adapter that raises, tracking that raises after the relay
  answered, a template that cannot be rendered, a blank Sender Identity field,
  a default integration that is not one of the site's.
  """
  # Swaps global app env (`:swoosh, :api_client`, the email provider, the
  # built-in mailer's config, template paths).
  use PhoenixKit.DataCase, async: false

  import ExUnit.CaptureLog
  import Swoosh.Email

  alias PhoenixKit.Integrations
  alias PhoenixKit.Mailer
  alias PhoenixKit.MailerFailureModesTest.AnsweringApiClient
  alias PhoenixKit.MailerFailureModesTest.ClauselessApiClient
  alias PhoenixKit.MailerFailureModesTest.ClauselessInterceptProvider
  alias PhoenixKit.MailerFailureModesTest.ExitingApiClient
  alias PhoenixKit.MailerFailureModesTest.ExitingInterceptProvider
  alias PhoenixKit.MailerFailureModesTest.NilCallingApiClient
  alias PhoenixKit.MailerFailureModesTest.OddEnqueueProvider
  alias PhoenixKit.MailerFailureModesTest.OkApiClient
  alias PhoenixKit.MailerFailureModesTest.RaisingAfterSendProvider
  alias PhoenixKit.MailerFailureModesTest.RaisingApiClient
  alias PhoenixKit.MailerFailureModesTest.RaisingEnqueueProvider
  alias PhoenixKit.MailerFailureModesTest.RaisingInterceptProvider
  alias PhoenixKit.MailerFailureModesTest.RecordingProvider
  alias PhoenixKit.MailerFailureModesTest.ThrowingAfterSendProvider
  alias PhoenixKit.MailerFailureModesTest.ThrowingApiClient
  alias PhoenixKit.MailerFailureModesTest.ThrowingInterceptProvider
  alias PhoenixKit.Notifications.DeliveryWorker
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.Fixtures
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKit.Users.Auth.UserNotifier
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.MagicLinkRegistration
  alias PhoenixKit.Users.WelcomeEmailWorker

  defp put_env(app, key, value) do
    previous = Application.fetch_env(app, key)

    on_exit(fn ->
      case previous do
        {:ok, v} -> Application.put_env(app, key, v)
        :error -> Application.delete_env(app, key)
      end
    end)

    Application.put_env(app, key, value)
  end

  defp brevo_connection(opts \\ []) do
    {:ok, %{uuid: uuid}} =
      Integrations.add_connection(
        "brevo_api",
        "brevo #{System.unique_integer([:positive])}",
        nil,
        opts
      )

    {:ok, _} = Integrations.save_setup(uuid, %{"api_key" => "xkeysib-test"}, nil, opts)
    uuid
  end

  @doc false
  def raises, do: raise("relay said no")

  @doc false
  def exits, do: exit(:relay_gone)

  @doc false
  def throws, do: throw(:relay_said_no)

  defp message do
    new()
    |> to("to@example.com")
    |> Swoosh.Email.from("from@example.com")
    |> subject("Hello")
    |> text_body("Hi")
  end

  describe "the Swoosh API client switched off (phx.new's dev.exs)" do
    test "an integration send answers an error naming the cause instead of raising" do
      put_env(:swoosh, :api_client, false)
      uuid = brevo_connection()

      capture_log(fn ->
        assert {:error, :swoosh_api_client_disabled} =
                 Mailer.deliver_via_integration(message(), uuid)
      end)
    end

    test "nil reads the same as false" do
      put_env(:swoosh, :api_client, nil)
      uuid = brevo_connection()

      capture_log(fn ->
        assert {:error, :swoosh_api_client_disabled} =
                 Mailer.deliver_via_integration(message(), uuid)
      end)
    end

    test "an auth email through the default integration fails as an error, not a raise" do
      put_env(:swoosh, :api_client, false)
      {:ok, _} = Settings.update_setting("default_email_integration_uuid", brevo_connection())

      user = %User{uuid: UUIDv7.generate(), email: "someone@example.com"}

      capture_log(fn ->
        assert {:error, :swoosh_api_client_disabled} =
                 UserNotifier.deliver_reset_password_instructions(user, "https://x.test/reset")
      end)
    end
  end

  test "a nil.post/4 inside a configured client is not reported as a switched-off client" do
    put_env(:swoosh, :api_client, NilCallingApiClient)
    uuid = brevo_connection()

    capture_log(fn ->
      assert {:error, {:delivery_exception, UndefinedFunctionError}} =
               Mailer.deliver_via_integration(message(), uuid)
    end)
  end

  test "an adapter that raises is an error naming only the exception's module" do
    put_env(:swoosh, :api_client, RaisingApiClient)
    uuid = brevo_connection()

    log =
      capture_log(fn ->
        assert {:error, {:delivery_exception, RuntimeError}} =
                 Mailer.deliver_via_integration(message(), uuid)
      end)

    refute log =~ "SUPERSECRET"
  end

  describe "an adapter that answers with the message, or an exception holding it" do
    @link "https://site.test/users/magic-link/SIGNIN-TOKEN"

    test "only the struct's name reaches the log, however deep it lies" do
      put_env(:swoosh, :api_client, AnsweringApiClient)
      uuid = brevo_connection()
      email = text_body(message(), "Sign in: " <> @link)

      for {name, answer} <- [
            {"KeyError", &%KeyError{key: :relay, term: &1}},
            {"MatchError", &%MatchError{term: &1}},
            {"FunctionClauseError",
             &%FunctionClauseError{module: __MODULE__, function: :post, arity: 1, args: [&1]}},
            {"CaseClauseError", &{:shutdown, %{cause: [%CaseClauseError{term: &1}]}}},
            {"MatchError", &%Finch.Error{reason: %MatchError{term: &1}}},
            {"Swoosh.Email", &{:badmatch, &1}},
            {"Swoosh.Email", &%{request: [&1]}}
          ] do
        Process.put(:answer, answer)

        log =
          capture_log(fn ->
            assert {:error, _unchanged} = Mailer.deliver_via_integration(email, uuid)
          end)

        assert log =~ "[PhoenixKit.Mailer] FAILED", name
        assert log =~ name
        refute log =~ "SIGNIN-TOKEN", name
      end
    end
  end

  describe "what the log keeps of an adapter that failed" do
    test "one entry: the exception's name and where, without any argument" do
      put_env(:swoosh, :api_client, ClauselessApiClient)
      uuid = brevo_connection()
      email = text_body(message(), "BODY-MARKER-7f3a")

      log =
        capture_log(fn ->
          assert {:error, {:delivery_exception, FunctionClauseError}} =
                   Mailer.deliver_via_integration(email, uuid)
        end)

      assert [_before, entry] = String.split(log, "[PhoenixKit.Mailer] send failed: ")
      assert entry =~ "FunctionClauseError"
      assert entry =~ "ClauselessApiClient.accept/4"
      assert entry =~ ~r/mailer_failure_modes_test\.exs:\d+/
      refute log =~ "xkeysib-test"
      refute log =~ "BODY-MARKER-7f3a"
      refute log =~ "to@example.com"
      refute log =~ "mail not sent"
    end

    test "one entry for a failure around the adapter, without any argument" do
      put_env(:phoenix_kit, :email_provider, ClauselessInterceptProvider)
      email = text_body(message(), "BODY-MARKER-7f3a")

      log =
        capture_log(fn ->
          assert {:error, {:not_sent, FunctionClauseError}} = Mailer.deliver_email(email)
        end)

      assert [_before, entry] = String.split(log, "[PhoenixKit.Mailer] mail not sent: ")
      assert entry =~ "FunctionClauseError raised"
      assert entry =~ "ClauselessInterceptProvider.accept/2"
      assert entry =~ ~r/mailer_failure_modes_test\.exs:\d+/
      refute log =~ "send failed"
      refute log =~ "BODY-MARKER-7f3a"
      refute log =~ "to@example.com"
    end

    test "not the reason of an exit around the adapter" do
      put_env(:phoenix_kit, :email_provider, ExitingInterceptProvider)

      log = capture_log(fn -> Mailer.deliver_email(message()) end)

      assert log =~ "[PhoenixKit.Mailer] mail not sent: exit"
      assert log =~ "ExitingInterceptProvider.intercept_before_send/2"
      refute log =~ "boom"
    end

    test "a throw in the adapter reads as maybe sent" do
      put_env(:swoosh, :api_client, ThrowingApiClient)
      uuid = brevo_connection()

      log =
        capture_log(fn ->
          assert {:error, {:delivery_exception, :throw}} =
                   Mailer.deliver_via_integration(message(), uuid)
        end)

      assert [_before, entry] = String.split(log, "[PhoenixKit.Mailer] send failed: ")
      assert entry =~ "throw"
      assert entry =~ "ThrowingApiClient.post/4"
      refute log =~ "mail not sent"
      refute log =~ "THROWN-SECRET"
    end

    test "a throw before the handoff reads as not sent" do
      put_env(:phoenix_kit, :email_provider, ThrowingInterceptProvider)

      log =
        capture_log(fn ->
          assert {:error, {:not_sent, :throw}} = Mailer.deliver_email(message())
        end)

      assert log =~ "[PhoenixKit.Mailer] mail not sent: throw"
      assert log =~ "ThrowingInterceptProvider.intercept_before_send/2"
      refute log =~ "THROWN-SECRET"
    end

    test "a throw after the relay answered keeps the relay's answer" do
      put_env(:swoosh, :api_client, OkApiClient)
      put_env(:phoenix_kit, :email_provider, ThrowingAfterSendProvider)
      uuid = brevo_connection()

      log =
        capture_log(fn ->
          assert {:ok, %{id: "test-message-id"}} =
                   Mailer.deliver_via_integration(message(), uuid)
        end)

      assert log =~ "handle_after_send/2 threw; result kept"
      assert log =~ "ThrowingAfterSendProvider.handle_after_send/2"
      refute log =~ "THROWN-SECRET"
    end

    test "not the exception's message" do
      put_env(:swoosh, :api_client, RaisingApiClient)
      uuid = brevo_connection()

      log = capture_log(fn -> Mailer.deliver_via_integration(message(), uuid) end)

      assert log =~ "[PhoenixKit.Mailer] send failed: RuntimeError"
      assert log =~ "RaisingApiClient.post/4"
      refute log =~ "SUPERSECRET"
    end

    test "not the reason of an exit" do
      put_env(:swoosh, :api_client, ExitingApiClient)
      uuid = brevo_connection()

      log =
        capture_log(fn ->
          assert {:error, {:delivery_exception, :exit}} =
                   Mailer.deliver_via_integration(message(), uuid)
        end)

      assert log =~ "[PhoenixKit.Mailer] send failed: exit"
      assert log =~ "ExitingApiClient.post/4"
      refute log =~ "boom"
    end
  end

  test "tracking that raises after the relay answered keeps the relay's answer" do
    put_env(:swoosh, :api_client, OkApiClient)
    put_env(:phoenix_kit, :email_provider, RaisingAfterSendProvider)
    uuid = brevo_connection()

    log =
      capture_log(fn ->
        assert {:ok, %{id: "test-message-id"}} = Mailer.deliver_via_integration(message(), uuid)
      end)

    assert log =~ "handle_after_send/2 raised RuntimeError; result kept"
    assert log =~ "RaisingAfterSendProvider.handle_after_send/2"
  end

  test "the static Amazon SES mailer with a blank region is refused before the adapter" do
    put_env(:phoenix_kit, PhoenixKit.Mailer,
      adapter: Swoosh.Adapters.AmazonSES,
      region: "",
      access_key: "AKIAEXAMPLE",
      secret: "SUPERSECRET"
    )

    log =
      capture_log(fn ->
        assert {:error, {:incomplete_credentials, ["region"]}} = Mailer.deliver_email(message())
      end)

    refute log =~ "SUPERSECRET"
  end

  test "a template that cannot be rendered is an error, not a raise" do
    # A template path that is not a path makes the override lookup raise, the
    # way a Markdown library without its parser did (mdex 0.16).
    put_env(:phoenix_kit, :template_paths, [:not_a_path])
    user = %User{uuid: UUIDv7.generate(), email: "someone@example.com"}

    capture_log(fn ->
      assert {:error, {:render_failed, _}} =
               UserNotifier.deliver_reset_password_instructions(user, "https://x.test/reset")

      assert {:error, {:render_failed, _}} =
               Mailer.send_magic_link_email(user, "https://x.test/magic")
    end)
  end

  describe "a blank Sender Identity field" do
    test "falls back to the built-in default instead of an empty sender" do
      {:ok, _} = Settings.update_setting("from_email", "")
      {:ok, _} = Settings.update_setting("from_name", "  ")

      assert Mailer.get_from_email() == "noreply@localhost"
      assert Mailer.get_from_name() == "PhoenixKit"
    end

    test "falls back to the application config before the default" do
      put_env(:phoenix_kit, :from_email, "config@example.com")
      put_env(:phoenix_kit, :from_name, "Config Name")
      {:ok, _} = Settings.update_setting("from_email", "")
      {:ok, _} = Settings.update_setting("from_name", "")

      assert Mailer.get_from_email() == "config@example.com"
      assert Mailer.get_from_name() == "Config Name"
    end

    test "the auth emails use the same sender" do
      {:ok, _} = Settings.update_setting("from_email", "")
      user = %User{uuid: UUIDv7.generate(), email: "someone@example.com"}

      assert {:ok, email} =
               UserNotifier.deliver_reset_password_instructions(user, "https://x.test/reset")

      assert email.from == {"PhoenixKit", "noreply@localhost"}
    end
  end

  test "a personal connection stored as the default is not used for the site's mail" do
    user = Fixtures.user_fixture()
    personal = brevo_connection(owner: {:user, user.uuid})
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", personal)
    put_env(:swoosh, :api_client, OkApiClient)

    # Through the built-in (Test adapter) mailer, not the personal Brevo key.
    assert {:ok, _} = Mailer.deliver_email(message())
    assert_received {:email, _}
    refute_received :api_client_posted
  end

  test "the magic-link registration mail states the configured expiry" do
    put_env(:phoenix_kit, :magic_link_for_registration_expiry_minutes, 45)

    assert {:ok, email} =
             UserNotifier.deliver_magic_link_registration("new@example.com", "https://x.test/r")

    assert email.text_body =~ "45 minutes"
    refute email.text_body =~ "30 minutes"
  end

  test "the magic-link sign-in mail states the configured expiry" do
    put_env(:phoenix_kit, :magic_link_for_login_expiry_minutes, 5)
    user = Fixtures.user_fixture()

    assert {:ok, _} = Mailer.send_magic_link_email(user, "https://x.test/m")

    assert_received {:email, email}
    assert email.text_body =~ "expires in 5 minutes"
    refute email.text_body =~ "15 minutes"
  end

  test "an interceptor that raises is an error from both send functions, not a raise" do
    put_env(:phoenix_kit, :email_provider, RaisingInterceptProvider)
    put_env(:swoosh, :api_client, OkApiClient)
    uuid = brevo_connection()

    # The interceptor runs before the message is offered to a queue or handed
    # to an adapter: certainly not sent, so the reason says so and a caller
    # may retry (`{:delivery_exception, _}` means "may have gone out").
    capture_log(fn ->
      assert {:error, {:not_sent, RuntimeError}} = Mailer.deliver_email(message())

      assert {:error, {:not_sent, RuntimeError}} =
               Mailer.deliver_via_integration(message(), uuid)
    end)

    refute_received :api_client_posted
  end

  test "a raise in the queue offer may have queued the message, so it is not a certain non-send" do
    put_env(:phoenix_kit, :email_provider, RaisingEnqueueProvider)

    capture_log(fn ->
      assert {:error, {:delivery_exception, RuntimeError}} = Mailer.deliver_email(message())
    end)
  end

  test "an answer outside the queue's contract is logged by its shape, not its value" do
    put_env(:phoenix_kit, :email_provider, OddEnqueueProvider)
    email = text_body(message(), "https://site.test/users/reset-password/zz-reset-token")

    log = capture_log(fn -> Mailer.deliver_email(email) end)

    assert log =~ "maybe_enqueue/2 returned a tuple of size 2 tagged :error; sending inline"
    refute log =~ "zz-reset-token"
  end

  test "an adapter or an interceptor that exits is an error, not an exit" do
    put_env(:swoosh, :api_client, ExitingApiClient)
    uuid = brevo_connection()

    capture_log(fn ->
      assert {:error, {:delivery_exception, :exit}} =
               Mailer.deliver_via_integration(message(), uuid)
    end)

    put_env(:phoenix_kit, :email_provider, ExitingInterceptProvider)

    capture_log(fn ->
      assert {:error, {:not_sent, :exit}} = Mailer.deliver_email(message())

      assert {:error, {:not_sent, :exit}} =
               Mailer.deliver_via_integration(message(), uuid)
    end)
  end

  test "send_from_template/4 is an error, not a raise, when it cannot be rendered" do
    put_env(:phoenix_kit, :template_paths, [:not_a_path])

    capture_log(fn ->
      assert {:error, {:render_failed, _}} =
               Mailer.send_from_template("anything", "to@example.com", %{},
                 defaults: %{subject: "s", text: "t"}
               )
    end)
  end

  test "a registration link whose send raised inside the adapter keeps its token" do
    # The relay may have taken the message before the adapter raised or exited:
    # a deleted token would leave a delivered mail with a dead link.
    put_env(:swoosh, :api_client, RaisingApiClient)
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", brevo_connection())
    address = "kept-#{System.unique_integer([:positive])}@example.com"

    capture_log(fn ->
      assert {:error, {:delivery_exception, RuntimeError}} =
               MagicLinkRegistration.send_registration_link(address)
    end)

    assert Repo.get_by(UserToken, sent_to: address, context: "magic_link_registration")
  end

  test "a registration link that could not be rendered leaves no token behind" do
    put_env(:phoenix_kit, :template_paths, [:not_a_path])
    address = "dropped-#{System.unique_integer([:positive])}@example.com"

    capture_log(fn ->
      assert {:error, {:render_failed, _}} = MagicLinkRegistration.send_registration_link(address)
    end)

    refute Repo.get_by(UserToken, sent_to: address)
  end

  test "the one-call welcome email is an error, not a raise, when it cannot be rendered" do
    put_env(:phoenix_kit, :template_paths, [:not_a_path])
    user = %User{uuid: UUIDv7.generate(), email: "someone@example.com"}

    capture_log(fn ->
      assert {:error, {:render_failed, _}} = UserNotifier.deliver_welcome(user)
    end)
  end

  test "a send through the default integration is attributed to the connection's provider" do
    # `send_magic_link_email/3` stamps the static mailer's provider before the
    # transport is resolved; kept, it hid the connection from the tracking
    # (no configuration set, no message id).
    put_env(:phoenix_kit, :email_provider, RecordingProvider)
    put_env(:swoosh, :api_client, OkApiClient)
    {:ok, _} = Settings.update_setting("default_email_integration_uuid", brevo_connection())
    user = %User{uuid: UUIDv7.generate(), email: "someone@example.com"}

    capture_log(fn ->
      assert {:ok, _} = Mailer.send_magic_link_email(user, "https://x.test/magic")
    end)

    assert_received {:intercepted_opts, opts}
    assert opts[:provider] == "brevo_api"
  end

  test "an auth email names its template and its account for tracking" do
    put_env(:phoenix_kit, :email_provider, RecordingProvider)
    user = Fixtures.user_fixture()

    assert {:ok, _} =
             UserNotifier.deliver_reset_password_instructions(user, "https://x.test/reset")

    assert_received {:intercepted_opts, opts}
    assert opts[:template_name] == "reset_password"
    assert opts[:user_uuid] == user.uuid
  end

  describe "the SMTP send deadline" do
    test "an SMTP send runs in its own process" do
      assert Mailer.within_send_deadline(Swoosh.Adapters.SMTP, fn -> self() end) != self()
    end

    test "other adapters send on the calling process" do
      assert Mailer.within_send_deadline(Swoosh.Adapters.Test, fn -> self() end) == self()
    end

    test "a send past the deadline is stopped and reads as maybe sent" do
      parent = self()

      result =
        Mailer.within_send_deadline(
          Swoosh.Adapters.SMTP,
          fn ->
            send(parent, {:sender, self()})
            Process.sleep(5_000)
          end,
          50
        )

      assert result == {:error, {:delivery_exception, :timeout}}
      assert_received {:sender, pid}
      refute Process.alive?(pid)
    end

    test "a raise inside the send reaches the caller's guard unchanged" do
      assert_raise RuntimeError, "relay said no", fn ->
        Mailer.within_send_deadline(Swoosh.Adapters.SMTP, fn -> raise "relay said no" end)
      end
    end

    test "a raise, an exit or a throw inside the send keeps the stack of where it happened" do
      for {kind, name} <- [error: :raises, exit: :exits, throw: :throws] do
        send = Function.capture(__MODULE__, name, 0)

        stack =
          try do
            Mailer.within_send_deadline(Swoosh.Adapters.SMTP, send)
          catch
            ^kind, _reason -> __STACKTRACE__
          end

        assert Enum.any?(stack, &match?({__MODULE__, ^name, 0, _}, &1)), "#{kind}: stack lost"
      end
    end

    test "the workers that send one mail stop after the deadline, not before" do
      deadline = Mailer.smtp_send_timeout()
      assert WelcomeEmailWorker.timeout(%Oban.Job{}) > deadline
      assert DeliveryWorker.timeout(%Oban.Job{}) > deadline
    end
  end
end
