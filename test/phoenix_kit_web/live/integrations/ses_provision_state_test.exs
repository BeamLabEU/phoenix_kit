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
        name: "Amazon SES",
        region: "eu-north-1",
        user_name: "phoenixkit-ses-site-main",
        delete_admin_key?: true
      }
    }

    %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, provision: Map.merge(base, provision)}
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
      assert socket.assigns.testing == true
      assert_received :do_test_connection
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
    test "are trimmed, a blank token is none, and anything but text is blank" do
      credentials =
        AdminCredentials.from_params(%{
          "admin_access_key_id" => "  AKIA1  ",
          "admin_secret_password" => " s3cret ",
          "admin_session_token_password" => "   "
        })

      assert credentials.access_key_id == "AKIA1"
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
end
