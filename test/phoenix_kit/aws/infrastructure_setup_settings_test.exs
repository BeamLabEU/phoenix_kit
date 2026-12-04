defmodule PhoenixKit.AWS.InfrastructureSetupSettingsTest do
  # async: false -- the recorder swaps the global ExAws HTTP client.
  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.AWS.InfrastructureSetup
  alias PhoenixKit.Settings
  alias PhoenixKit.Test.AwsHttpRecorder

  @app_key "AKIAAPPAPPAPPAPPAPPP"
  @app_secret "app-level-secret-must-not-leak"

  setup do
    saved = Application.get_env(:phoenix_kit, :aws)

    Application.put_env(:phoenix_kit, :aws,
      access_key_id: @app_key,
      secret_access_key: @app_secret,
      region: "eu-central-2"
    )

    on_exit(fn ->
      if saved,
        do: Application.put_env(:phoenix_kit, :aws, saved),
        else: Application.delete_env(:phoenix_kit, :aws)
    end)
  end

  defp stop_after_identity do
    AwsHttpRecorder.install(fn
      {_method, "https://sts." <> _, _headers, _body} ->
        {403,
         "<ErrorResponse><Error><Type>Sender</Type><Code>InvalidClientTokenId</Code><Message>no</Message></Error></ErrorResponse>"}
    end)
  end

  defp signed_with(headers) do
    {_, authorization} =
      Enum.find(headers, fn {name, _} -> String.downcase(name) == "authorization" end)

    authorization
  end

  test "a stored blank setting does not shadow the app's keys" do
    {:ok, _} = Settings.update_setting("aws_access_key_id", "")
    {:ok, _} = Settings.update_setting("aws_secret_access_key", "")
    stop_after_identity()

    assert {:error, "get_account_id", _} = InfrastructureSetup.run(project_name: "test")

    assert_received {:aws_http, :post, _url, headers, _body}
    assert signed_with(headers) =~ "Credential=#{@app_key}/"
  end

  test "a stored key is used before the app's" do
    {:ok, _} = Settings.update_setting("aws_access_key_id", "AKIASTOREDSTOREDSTOR")
    {:ok, _} = Settings.update_setting("aws_secret_access_key", "stored-secret-must-not-leak")
    stop_after_identity()

    assert {:error, "get_account_id", _} = InfrastructureSetup.run(project_name: "test")

    assert_received {:aws_http, :post, _url, headers, _body}
    assert signed_with(headers) =~ "Credential=AKIASTOREDSTOREDSTOR/"
  end

  test "blank everywhere is the validation error, with no request" do
    Application.put_env(:phoenix_kit, :aws, region: "eu-central-2")
    {:ok, _} = Settings.update_setting("aws_access_key_id", "  ")
    {:ok, _} = Settings.update_setting("aws_secret_access_key", "")
    stop_after_identity()

    assert {:error, "validation", reason} = InfrastructureSetup.run(project_name: "test")
    assert reason =~ "credentials not found"
    refute_received {:aws_http, _, _, _, _}
  end
end
