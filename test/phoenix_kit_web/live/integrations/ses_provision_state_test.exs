defmodule PhoenixKitWeb.Live.Integrations.SESProvisionStateTest do
  @moduledoc """
  What the state of the temporary admin key form does with a task that stopped,
  and with the admin credentials of a form: the paths the page cannot reach
  because the provisioner never lets a task stop.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias PhoenixKit.AWS.AdminCredentials
  alias PhoenixKit.AWS.IssuedKey
  alias PhoenixKit.Test.IamCanned
  alias PhoenixKitWeb.Live.Integrations.SESProvisionState

  defp socket(provision \\ %{}) do
    base = %{
      running?: true,
      stage: :provisioning,
      attempt: 1,
      outcome: nil,
      copy: nil,
      pending: %{
        mode: :new,
        uuid: "saved-uuid",
        name: "Amazon SES",
        region: "eu-north-1",
        user_name: "phoenixkit-ses-site-main",
        delete_admin_key?: true,
        admin_temporary?: false
      }
    }

    %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, uuid: "saved-uuid", provision: Map.merge(base, provision)}
    }
  end

  defp state(socket), do: socket.assigns.provision

  describe "a task that stopped" do
    test "the first one is an unexpected stop, and the exit reason is not kept" do
      reason =
        {%RuntimeError{message: IamCanned.admin_secret()},
         [{Mod, :fun, [IamCanned.admin_secret()], []}]}

      socket = SESProvisionState.provisioned(socket(), {:exit, reason})

      assert state(socket).running? == false
      assert state(socket).outcome == {:error, :stopped}
      refute inspect(socket.assigns, limit: :infinity) =~ IamCanned.admin_secret()
    end

    test "the second one reports the admin key as not known to be deleted" do
      socket = socket(%{stage: :activating})

      socket = SESProvisionState.activated(socket, {:exit, :killed})

      assert state(socket).running? == false
      assert {:done, %{admin: :unknown, ready?: false}} = state(socket).outcome
    end
  end

  describe "the connection check after a run" do
    defp activated(socket, ready?) do
      SESProvisionState.activated(socket, {:ok, %{ready?: ready?, admin: :deleted}})
    end

    test "runs when the key works and the page still shows the saved connection" do
      socket = activated(socket(%{stage: :activating}), true)

      assert socket.assigns.testing == true
      assert_received :do_test_connection
    end

    test "does not run when the key was not accepted in time: the status stays as saved" do
      socket = activated(socket(%{stage: :activating}), false)

      refute Map.get(socket.assigns, :testing)
      refute_received :do_test_connection
      assert {:done, %{ready?: false}} = state(socket).outcome
    end

    test "does not run on a page that shows another connection or a new form" do
      for uuid <- ["another-uuid", nil] do
        socket = socket(%{stage: :activating})
        socket = %{socket | assigns: Map.put(socket.assigns, :uuid, uuid)}
        socket = activated(socket, true)

        refute Map.get(socket.assigns, :testing)
        refute_received :do_test_connection

        # The result is still told, with the admin key's fate.
        assert {:done, %{admin: :deleted}} = state(socket).outcome
        assert state(socket).running? == false
      end
    end

    test "does not run for a connection that was never saved" do
      socket = socket(%{stage: :activating, pending: %{mode: :new, uuid: nil, user_name: "u"}})

      socket = activated(socket, true)

      refute Map.get(socket.assigns, :testing)
      refute_received :do_test_connection
    end
  end

  describe "start/2" do
    test "an exception it did not expect is a stopped run, not a crash, and names nothing" do
      params = %{
        "admin_access_key_id" => IamCanned.admin_key_id(),
        "admin_secret_password" => IamCanned.admin_secret(),
        "admin_session_token_password" => IamCanned.admin_token()
      }

      # No region in the assigns: the first check raises a KeyError, whose message
      # would print the assigns.
      log =
        capture_log(fn ->
          socket = SESProvisionState.start(socket(%{running?: false}), params)

          assert state(socket).running? == false
          assert state(socket).outcome == {:error, :stopped}
          # Nothing was run: the previous run's names are not shown for this one.
          assert state(socket).pending == nil
        end)

      assert log =~ "KeyError"

      for secret <- IamCanned.secrets(), do: refute(log =~ secret)
    end

    test "ignores a form submitted while a run goes" do
      socket = socket()
      assert SESProvisionState.start(socket, %{}) == socket
    end
  end

  describe "the form's credentials" do
    # The ID is what `inspect/1` shows and the one parameter the log filter does
    # not cover: a secret pasted into the wrong box must not be kept as an ID.
    test "an Access Key ID that is not shaped like one is dropped, and the pair is not valid" do
      secret = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"

      for id <- [secret, "AKIA1", "akiaexampleadmin0001", "AKIA EXAMPLE ADMIN 01", "x.evil/"] do
        credentials =
          AdminCredentials.from_params(%{
            "admin_access_key_id" => id,
            "admin_secret_password" => "s3cret"
          })

        refute AdminCredentials.valid?(credentials)
        assert credentials.access_key_id == ""
        refute inspect(credentials) =~ "wJalrXUtnFEMI"
      end
    end

    test "are trimmed, a blank token is none, and anything but text is blank" do
      credentials =
        AdminCredentials.from_params(%{
          "admin_access_key_id" => "  AKIAEXAMPLEADMIN0001  ",
          "admin_secret_password" => " s3cret ",
          "admin_session_token_password" => "   "
        })

      assert credentials.access_key_id == "AKIAEXAMPLEADMIN0001"
      assert credentials.secret_access_key == "s3cret"
      assert credentials.session_token == nil
      assert AdminCredentials.valid?(credentials)

      blank =
        AdminCredentials.from_params(%{
          "admin_access_key_id" => 5,
          "admin_secret_password" => nil
        })

      refute AdminCredentials.valid?(blank)
      refute AdminCredentials.valid?(AdminCredentials.from_params("not a map"))
    end

    test "a key that starts with ASIA is a temporary one" do
      temporary = AdminCredentials.from_params(%{"admin_access_key_id" => "ASIAFAKETEMP0000001"})
      permanent = AdminCredentials.from_params(%{"admin_access_key_id" => "AKIAFAKE0000000001"})

      assert AdminCredentials.temporary?(temporary)
      refute AdminCredentials.temporary?(permanent)
    end

    test "print the key ID only" do
      credentials =
        AdminCredentials.from_params(%{
          "admin_access_key_id" => IamCanned.admin_key_id(),
          "admin_secret_password" => IamCanned.admin_secret(),
          "admin_session_token_password" => IamCanned.admin_token()
        })

      printed = inspect(credentials, limit: :infinity)
      assert printed =~ IamCanned.admin_key_id()
      refute printed =~ IamCanned.admin_secret()
      refute printed =~ IamCanned.admin_token()

      key = %IssuedKey{
        access_key_id: IamCanned.new_key_id(),
        secret_access_key: IamCanned.new_secret()
      }

      printed = inspect(key, limit: :infinity)
      assert printed =~ IamCanned.new_key_id()
      refute printed =~ IamCanned.new_secret()
    end
  end

  describe "the sources that hold the secrets" do
    @root Path.expand("../../../..", __DIR__)
    @sources ~w(
      lib/phoenix_kit/aws/admin_credentials.ex
      lib/phoenix_kit/aws/issued_key.ex
      lib/phoenix_kit/aws/iam_provisioner.ex
      lib/phoenix_kit/aws/sanitizing_http_client.ex
      lib/phoenix_kit_web/live/integrations/ses_provision_state.ex
      lib/phoenix_kit_web/components/core/ses_provision.ex
    )

    # The page process also handles the event that carries the admin secret in its
    # params; it must write nothing either (supervisord logs stdout and stderr).
    @printing_sources @sources ++ ["lib/phoenix_kit_web/live/settings/integration_form.ex"]

    # Code only: no comment lines, no @doc/@moduledoc text.
    defp code(path) do
      @root
      |> Path.join(path)
      |> File.read!()
      |> String.replace(~r/@(?:module)?doc\s+"""\n.*?\n\s*"""/s, "")
      |> String.split("\n")
      |> Enum.reject(&String.match?(&1, ~r/^\s*#/))
      |> Enum.join("\n")
    end

    test "print nothing: no IO, dbg, display, stderr, logger-backend or telemetry call" do
      for path <- @printing_sources do
        refute code(path) =~ ~r/\bIO\.(inspect|puts|write|binwrite|warn|binputs)\b/, path
        refute code(path) =~ ~r/\bdbg\(/, path
        refute code(path) =~ ~r/Kernel\.inspect/, path
        refute code(path) =~ ~r/:logger\./, path
        refute code(path) =~ ~r/:erlang\.display|:io\.format|:io\.put_chars/, path
        refute code(path) =~ ~r/:standard_error/, path
        refute code(path) =~ ~r/:telemetry\.execute/, path
      end
    end

    # The one place that formats a value is the log line that names an exception's
    # module. A secret held in a struct, a param or an exception's message never goes
    # through `inspect`. Logger calls are counted, so one that spans lines is counted too.
    test "inspect and Logger are used in one place, for the module of an exception" do
      for path <- @sources do
        inspects = Regex.scan(~r/(?<![A-Za-z_.])inspect\([^)]*\)/, code(path))
        loggers = Regex.scan(~r/Logger\.\w+\(/, code(path))

        {inspects_allowed, loggers_allowed} =
          if path == "lib/phoenix_kit_web/live/integrations/ses_provision_state.ex",
            do: {[["inspect(error.__struct__)"]], 2},
            else: {[], 0}

        assert inspects == inspects_allowed, path
        assert length(loggers) == loggers_allowed, path
      end
    end
  end
end
