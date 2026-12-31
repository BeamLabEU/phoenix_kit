defmodule PhoenixKit.Integrations.ConnectionCheckRedactionTest do
  @moduledoc """
  A failed connection check never writes the credential it tested into the log:
  neither through the arguments in a crash's stack trace, nor through the value
  an HTTP client quotes when it refuses to send it.
  """
  # Sets `:telegram_api_base`, and reads the whole log.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias PhoenixKit.Integrations.Probe
  alias PhoenixKit.Integrations.Validators

  @secret "S3cr3tValue99xyz"

  test "a check that crashes does not log the arguments of the failed call" do
    log =
      capture_log(fn ->
        assert {:error, _} = Probe.run(fn -> :gen_smtp_client.open(%{password: @secret}) end)
      end)

    assert log =~ "Connection check crashed"
    assert log =~ "gen_smtp_client"
    refute log =~ @secret
  end

  test "a check that exits does not log the credential in the reason" do
    log =
      capture_log(fn ->
        assert {:error, _} =
                 Probe.run(fn ->
                   exit({:timeout, {GenServer, :call, [:pool, [secret_access_key: @secret]]}})
                 end)
      end)

    assert log =~ "timeout"
    refute log =~ @secret
  end

  test "an exit says what happened and where, never an argument, named or not" do
    for {reason, shown} <- [
          {{:timeout, {GenServer, :call, [:pool, {:get, "/bot#{@secret}/getMe"}, 5000]}},
           "{:timeout, {GenServer, :call, 3}}"},
          {{{:badmatch, @secret}, [{Pool, :go, [@secret], []}]}, "details_not_logged"},
          {{%RuntimeError{message: @secret},
            [@secret, {Pool, :go, [@secret], [secret: @secret]}]}, "frame_not_logged"},
          {{:bad, @secret}, "{:bad, :details_not_logged}"},
          {@secret, "details_not_logged"},
          {:normal, ":normal"}
        ] do
      log = capture_log(fn -> assert {:error, _} = Probe.run(fn -> exit(reason) end) end)

      assert log =~ shown
      refute log =~ @secret
    end
  end

  test "a bot token the HTTP client refuses to send is not logged" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    previous = Application.get_env(:phoenix_kit, :telegram_api_base)
    Application.put_env(:phoenix_kit, :telegram_api_base, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      :gen_tcp.close(listener)

      if previous,
        do: Application.put_env(:phoenix_kit, :telegram_api_base, previous),
        else: Application.delete_env(:phoenix_kit, :telegram_api_base)
    end)

    log =
      capture_log(fn ->
        assert {:error, _} = Validators.telegram(%{"bot_token" => "123:#{@secret} \n"})
      end)

    assert log =~ "Telegram connection check failed"
    refute log =~ @secret
  end

  test "a crash with positional secrets, MatchError, or throw never leaks the secret" do
    bot_url = "https://api.telegram.org/bot12345:#{@secret}/getMe"

    positional_log =
      capture_log(fn ->
        assert {:error, _} = Probe.run(fn -> String.to_integer(bot_url) end)
      end)

    assert positional_log =~ "Connection check crashed"
    refute positional_log =~ @secret

    match_log =
      capture_log(fn ->
        assert {:error, _} =
                 Probe.run(fn ->
                   {:ok, _} = Process.get(:pk_redaction_probe_absent, {:error, @secret})
                 end)
      end)

    assert match_log =~ "Connection check crashed"
    refute match_log =~ @secret

    throw_log =
      capture_log(fn ->
        assert {:error, _} = Probe.run(fn -> throw(@secret) end)
      end)

    assert throw_log =~ "Connection check crashed"
    refute throw_log =~ @secret
  end
end
