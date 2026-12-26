defmodule PhoenixKit.Integrations.ElevenLabsProviderTest do
  @moduledoc """
  The ElevenLabs provider definition and its key check. The bodies are the ones
  the live API answers `GET /v1/user` with; the check is routed through
  `Req.Test` (`:integrations_check_req_options`), so no request leaves the
  suite.
  """
  use ExUnit.Case, async: false

  alias PhoenixKit.Integrations.{Providers, Validators}

  @key "sk_restricted-test-key"

  @missing_permissions %{
    "detail" => %{
      "status" => "missing_permissions",
      "code" => "unauthorized",
      "type" => "authentication_error",
      "message" =>
        "The API key you used is missing the permission user_read to execute this operation."
    }
  }

  @invalid_key %{
    "detail" => %{
      "type" => "authentication_error",
      "code" => "invalid_api_key",
      "message" => "API key is invalid.",
      "status" => "invalid_api_key"
    }
  }

  defp check(status, body, data \\ %{"api_key" => @key}) do
    test_pid = self()

    Validators.elevenlabs(data,
      plug: fn conn ->
        send(test_pid, {:request, conn})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(status, JSON.encode!(body))
      end
    )
  end

  test "the provider has a base URL and is not offered for chat" do
    assert "https://api.elevenlabs.io/v1" = Providers.base_url("elevenlabs")
    assert %{capabilities: capabilities} = Providers.get("elevenlabs")
    assert :text_to_speech in capabilities
    refute :ai_completions in capabilities
  end

  test "the instructions name the permissions and the key's own credit limit" do
    steps =
      for section <- Providers.get("elevenlabs").instructions,
          {text, _} <- section.steps,
          do: text

    text = Enum.join(steps, "\n")

    for word <- ["Text to Speech", "Voices", "Models", "User", "credit limit"],
        do: assert(text =~ word)
  end

  test "a good key passes, sent in xi-api-key and never as a Bearer token" do
    assert :ok = check(200, %{"user_id" => "u"}, %{"api_key" => " #{@key}\n"})
    assert_received {:request, conn}
    assert conn.request_path == "/v1/user"
    assert Plug.Conn.get_req_header(conn, "xi-api-key") == [@key]
    assert Plug.Conn.get_req_header(conn, "authorization") == []
  end

  test "a restricted key that may not read the account is a valid key" do
    assert {:ok, %{fact: fact}} = check(401, @missing_permissions)
    assert fact =~ "Restricted key"

    assert {:ok, %{fact: _}} =
             check(403, %{"detail" => %{"code" => "insufficient_permissions"}})
  end

  test "a wrong key is refused, with the 400 the API answers and with a 401" do
    assert {:error, "Invalid credentials"} = check(400, @invalid_key)
    assert {:error, "Invalid credentials"} = check(401, @invalid_key)
    assert {:error, "Invalid credentials"} = check(401, %{"detail" => "nope"})
  end

  test "other failures are not read as a verdict on the key" do
    assert {:error, "Access denied"} = check(403, %{})
    assert {:error, "Service error 500"} = check(500, %{"detail" => [%{"msg" => "x"}]})
  end

  test "no key makes no request" do
    assert {:error, "No credentials configured"} = check(200, %{}, %{"api_key" => " "})
    refute_received {:request, _}
  end

  test "Test Connection goes through this check" do
    previous = Application.fetch_env(:phoenix_kit, :integrations_check_req_options)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:phoenix_kit, :integrations_check_req_options, value)
        :error -> Application.delete_env(:phoenix_kit, :integrations_check_req_options)
      end
    end)

    Application.put_env(:phoenix_kit, :integrations_check_req_options,
      plug: fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(401, JSON.encode!(@missing_permissions))
      end
    )

    assert {:ok, %{fact: _}} =
             PhoenixKit.Integrations.validate_credentials("elevenlabs", %{"api_key" => @key})
  end
end
