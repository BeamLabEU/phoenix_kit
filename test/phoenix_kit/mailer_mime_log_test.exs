defmodule PhoenixKit.MailerMimeLogTest do
  @moduledoc """
  gen_smtp's MIME encoder writes a message's headers to the log at debug level;
  starting PhoenixKit keeps them out of it.
  """

  # async: false — sets the logger's levels for the whole node.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  setup do
    level = Logger.level()
    set = Logger.get_module_level(:mimemail)
    Logger.delete_module_level(:mimemail)
    Logger.configure(level: :debug)

    on_exit(fn ->
      Logger.configure(level: level)
      Logger.delete_module_level(:mimemail)
      for {module, set_level} <- set, do: Logger.put_module_level(module, set_level)
    end)
  end

  # What the SMTP and SES adapters do with a message before it leaves.
  defp encode do
    headers = [
      {"From", "site@example.org"},
      {"Subject", "Sign in to your account"},
      {"To", "person@example.org"}
    ]

    :mimemail.encode(
      {"text", "plain", headers, %{content_type_params: [{"charset", "utf-8"}]}, "body"}
    )
  end

  test "once PhoenixKit has started, encoding a message logs none of its headers" do
    PhoenixKit.Supervisor.init([])

    log = capture_log(fn -> assert encode() =~ "Sign in to your account" end)

    refute log =~ "Sign in to your account"
    refute log =~ "person@example.org"
  end

  test "a level the host has set for the module is left as it is" do
    Logger.put_module_level(:mimemail, :debug)

    PhoenixKit.Supervisor.init([])

    assert Logger.get_module_level(:mimemail) == [mimemail: :debug]
  end
end
