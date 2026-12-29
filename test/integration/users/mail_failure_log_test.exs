defmodule PhoenixKit.Integration.Users.MailFailureLogTest do
  @moduledoc """
  What is written down when an account or notification email fails: the reason
  with its credentials hidden, in the log and in the Oban job's errors.
  """

  # async: false — swaps the global mailer adapter and repo, and Oban runs under
  # a fixed name.
  use PhoenixKitWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.UserToken
  alias PhoenixKit.Users.OAuth
  alias PhoenixKit.Users.Roles
  alias PhoenixKit.Users.WelcomeEmail
  alias PhoenixKit.Users.WelcomeEmailWorker
  alias PhoenixKit.Utils.Routes

  @password "ValidPassword123!"

  # The invented key below has no known prefix and ends in a line break, so
  # only the shape of the term can give it away.
  @visible "zz-opaque-4b7e2d"

  defmodule RefusingAdapter do
    @moduledoc false
    use Swoosh.Adapter

    @impl true
    def deliver(_email, _config) do
      {:error,
       Finch.HTTPError.from_mint(%Mint.HTTPError{
         reason: {:invalid_header_value, "api-key", "zz-opaque-4b7e2d\n"},
         module: Mint.HTTP1
       })}
    end
  end

  # The same term inside the tuple that says the message may have gone out, so
  # the welcome job is cancelled and a notification is dropped.
  defmodule MaybeSentAdapter do
    @moduledoc false
    use Swoosh.Adapter

    @impl true
    def deliver(_email, _config),
      do: {:error, {:delivery_exception, {:request, [{"api-key", "zz-opaque-4b7e2d\n"}]}}}
  end

  # A host whose endpoint dies when asked for its address, which the welcome
  # email does while it is being built.
  defmodule ExitingHostWeb.Endpoint do
    @moduledoc false
    def url, do: exit({:request, [{"api-key", "zz-opaque-4b7e2d\n"}]})
  end

  defmodule ThrowingHostWeb.Endpoint do
    @moduledoc false
    def url, do: throw({:request, [{"api-key", "zz-opaque-4b7e2d\n"}]})
  end

  # The test repo, except that storing a confirmation token raises, with the
  # link in the exception's message.
  defmodule RaisingRepo do
    @moduledoc false
    alias PhoenixKit.Test.Repo, as: Real

    for {name, arity} <- Real.__info__(:functions), {name, arity} != {:insert!, 2} do
      args = Macro.generate_arguments(arity, __MODULE__)
      def unquote(name)(unquote_splicing(args)), do: Real.unquote(name)(unquote_splicing(args))
    end

    def insert!(%UserToken{context: "confirm"}, _opts),
      do: raise(ArgumentError, "cannot store https://site.test/users/confirm/SIGNIN-TOKEN")

    def insert!(struct, opts), do: Real.insert!(struct, opts)
  end

  # The test repo, except that storing a confirmation token exits the way a call
  # that dies mid-request does: with its arguments in the reason.
  defmodule ExitingRepo do
    @moduledoc false
    alias PhoenixKit.Test.Repo, as: Real

    for {name, arity} <- Real.__info__(:functions), {name, arity} != {:insert!, 2} do
      args = Macro.generate_arguments(arity, __MODULE__)
      def unquote(name)(unquote_splicing(args)), do: Real.unquote(name)(unquote_splicing(args))
    end

    def insert!(%UserToken{context: "confirm"}, _opts),
      do: exit({:timeout, {:request, [{"api-key", "zz-opaque-4b7e2d\n"}]}})

    def insert!(struct, opts), do: Real.insert!(struct, opts)
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:phoenix_kit, key)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:phoenix_kit, key, old)
        :error -> Application.delete_env(:phoenix_kit, key)
      end
    end)

    Application.put_env(:phoenix_kit, key, value)
  end

  defp unique_email, do: "mail-fail-#{System.unique_integer([:positive])}@example.com"

  defp register! do
    {:ok, user} = Auth.register_user(%{email: unique_email(), password: @password})
    user
  end

  defp confirmed! do
    {:ok, user} = Auth.admin_confirm_user(register!())
    user
  end

  setup do
    # The first registered user becomes Owner; keep that off the actors below.
    confirmed!()
    put_env(PhoenixKit.Mailer, adapter: RefusingAdapter)
    :ok
  end

  defp assert_hidden(text) do
    refute text =~ @visible
    assert text =~ "[FILTERED]"
  end

  # The address is masked in the line, which still names the account.
  defp assert_account_named(log, user) do
    refute log =~ user.email
    assert log =~ user.uuid
  end

  test "registration", %{conn: conn} do
    {:ok, view, _html} = live(conn, Routes.path("/users/register"))

    log =
      capture_log(fn ->
        view
        |> form("#registration_form", user: %{email: unique_email(), password: @password})
        |> render_submit()
      end)

    assert log =~ "Failed to send confirmation email"
    assert_hidden(log)
  end

  describe "a user an administrator creates" do
    setup %{conn: conn} do
      admin = confirmed!()
      Roles.assign_role(admin, "Admin")
      admin = Repo.get!(Auth.User, admin.uuid)
      {:ok, view, _html} = live(log_in_user(conn, admin), Routes.path("/admin/users/new"))
      %{view: view}
    end

    defp create(view) do
      capture_log(fn ->
        view
        |> form("#user_form", user: %{email: unique_email(), password: @password})
        |> render_submit()
      end)
    end

    test "the confirmation email is refused", %{view: view} do
      log = create(view)

      assert log =~ "got no confirmation email"
      assert_hidden(log)
    end

    test "building the confirmation email raises", %{view: view} do
      put_env(:repo, RaisingRepo)

      log = create(view)

      assert log =~ ~r/raised: ArgumentError\n +\S/
      assert log =~ "mail_failure_log_test.exs:"
      refute log =~ "SIGNIN-TOKEN"
    end

    test "sending the confirmation email exits", %{view: view} do
      put_env(:repo, ExitingRepo)

      log = create(view)

      assert log =~ "confirmation email for admin-created user"
      assert log =~ "exited"
      assert_hidden(log)
    end
  end

  test "a new OAuth account with an unproven address" do
    email = unique_email()

    log =
      capture_log(fn ->
        assert {:ok, _user} =
                 OAuth.handle_oauth_callback(%Ueberauth.Auth{
                   provider: :google,
                   uid: "uid_#{System.unique_integer([:positive])}",
                   info: %Ueberauth.Auth.Info{email: email, first_name: "Test"},
                   credentials: %Ueberauth.Auth.Credentials{token: "at"},
                   extra: %Ueberauth.Auth.Extra{raw_info: %{token: "tok", user: %{}}}
                 })
      end)

    assert log =~ "could not send OAuth confirmation mail"
    assert_hidden(log)
    assert_account_named(log, Auth.get_user_by_email(email))
  end

  test "a resend from the confirmation page", %{conn: conn} do
    {:ok, _} = Settings.update_boolean_setting("require_email_confirmation", true)
    user = register!()
    {:ok, view, _html} = live(log_in_user(conn, user), Routes.path("/users/confirm"))

    log =
      capture_log(fn ->
        view |> form("#resend_confirmation_form") |> render_submit()
      end)

    assert log =~ "Confirmation resend to user"
    assert_hidden(log)
    assert_account_named(log, user)
  end

  describe "a mail job" do
    setup do
      start_supervised!(
        {Oban, name: Oban, repo: PhoenixKit.Test.Repo, testing: :manual, queues: [], plugins: []}
      )

      :ok
    end

    defp job_errors(worker) do
      from(j in Oban.Job, where: j.worker == ^inspect(worker), select: j.errors)
      |> Repo.all()
      |> List.flatten()
      |> Enum.map_join("\n", & &1["error"])
    end

    defp run_jobs, do: capture_log(fn -> Oban.drain_queue(queue: :notifications) end)

    defp enqueue_welcome do
      {:ok, _} = Settings.update_setting(WelcomeEmail.setting_key(), "true")
      assert :enqueued = WelcomeEmail.after_confirmation(confirmed!())
    end

    # A parent module that is not a module fails the endpoint lookup inside the
    # build, and the exception's message quotes the value.
    # A message can quote anything the build was working on, a sign-in link in
    # no shape that redaction knows among it.
    test "a welcome email whose build raises is named, without the exception's message" do
      put_env(:parent_module, {:held, "https://site.test/users/magic-link/SIGNIN-TOKEN"})
      enqueue_welcome()

      log = run_jobs()
      errors = job_errors(WelcomeEmailWorker)

      # The line is followed by where it happened.
      assert log =~ ~r/failed: Protocol\.UndefinedError \(will retry\)\n +\(/
      assert errors =~ "Protocol.UndefinedError"
      refute log =~ "SIGNIN-TOKEN"
      refute errors =~ "SIGNIN-TOKEN"
    end

    for {kind, host} <- [exit: ExitingHost, throw: ThrowingHost] do
      test "a welcome email whose build ends in #{kind} records only which" do
        put_env(
          :parent_module,
          Module.concat(PhoenixKit.Integration.Users.MailFailureLogTest, unquote(host))
        )

        enqueue_welcome()

        log = run_jobs()
        errors = job_errors(WelcomeEmailWorker)

        assert log =~ "failed: #{unquote(kind)} (will retry)"
        assert errors =~ "#{unquote(kind)}"

        for text <- [log, errors] do
          refute text =~ @visible
          refute text =~ ":request"
        end
      end
    end

    test "a refused welcome email is retried, with the key out of the log and the job" do
      put_env(PhoenixKit.Mailer, adapter: RefusingAdapter)
      enqueue_welcome()

      log = run_jobs()

      assert log =~ "(will retry)"
      assert_hidden(log)
      assert_hidden(job_errors(WelcomeEmailWorker))
    end

    test "a welcome email that may have gone out keeps the key out of the log and the job" do
      put_env(PhoenixKit.Mailer, adapter: MaybeSentAdapter)
      enqueue_welcome()

      log = run_jobs()

      assert log =~ "it may have been sent; not retried"
      assert_hidden(log)
      assert_hidden(job_errors(WelcomeEmailWorker))
    end

    defp notify do
      {:ok, _} = Settings.update_boolean_setting("notifications_enabled", true)

      {:ok, user} =
        Auth.merge_user_custom_fields(
          confirmed!(),
          %{
            "notification_channel:email" => %{
              "types" => %{"comments.replies" => true},
              "cadences" => %{"comments.replies" => "immediate"}
            }
          },
          ensure_definitions: false
        )

      {:ok, _entry} =
        PhoenixKit.Activity.log(%{
          action: "comment.replied",
          module: "comments",
          actor_uuid: confirmed!().uuid,
          target_uuid: user.uuid,
          resource_type: "project",
          resource_uuid: Ecto.UUID.generate(),
          metadata: %{"title" => "Standup"}
        })

      :ok
    end

    test "a notification email keeps the key out of the job" do
      notify()
      run_jobs()

      assert_hidden(job_errors(PhoenixKit.Notifications.DeliveryWorker))
    end

    test "a dropped notification email keeps the key out of the log" do
      put_env(PhoenixKit.Mailer, adapter: MaybeSentAdapter)
      notify()
      level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: level) end)

      log = run_jobs()

      assert log =~ "delivery dropped"
      assert_hidden(log)
    end
  end
end
