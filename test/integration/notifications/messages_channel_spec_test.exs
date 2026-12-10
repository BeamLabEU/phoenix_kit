defmodule PhoenixKit.Integration.Notifications.MessagesChannelSpecTest do
  @moduledoc """
  Wording of a channel a module contributes (`Channel.message_spec/0`): the
  same checks and storage as e-mail and Telegram, with the limits kept per
  channel and part. The wording of e-mail and Telegram stays as it was: the
  default hashes below were taken before the change.
  """

  use PhoenixKit.DataCase, async: false

  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Notifications.Channels
  alias PhoenixKit.Notifications.Messages
  alias PhoenixKit.Test.ChannelsModule
  alias PhoenixKit.Test.RaisingChannel
  alias PhoenixKit.Test.SpecChannel
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User

  setup do
    Channels.reset_warnings()
    ModuleRegistry.register(ChannelsModule)

    Application.put_env(:phoenix_kit, :test_channels_module,
      channels: [SpecChannel, RaisingChannel]
    )

    on_exit(fn ->
      ModuleRegistry.unregister(ChannelsModule)
      Application.delete_env(:phoenix_kit, :test_channels_module)
    end)

    :ok
  end

  defp owner do
    %Scope{
      user: %User{uuid: Ecto.UUID.generate()},
      authenticated?: true,
      cached_roles: ["Owner"],
      cached_permissions: MapSet.new()
    }
  end

  describe "which channels have wording" do
    test "a shown channel with a spec, after e-mail and Telegram's own" do
      assert Messages.channels() == ["email", "telegram", "spec"]
      assert Messages.parts("spec") == ["text"]
      assert Messages.variables("spec") == ~w(title text url)
    end

    test "a channel whose spec fails has none, and does not break the others" do
      refute "raising" in Messages.channels()
      assert Messages.parts("raising") == []
      assert Messages.variables("raising") == []
      assert Messages.parts("email") == ~w(subject markdown)
      assert Messages.parts("telegram") == ~w(text)
    end

    test "a disabled module's channel has none" do
      Application.put_env(:phoenix_kit, :test_channels_module,
        enabled: false,
        channels: [SpecChannel]
      )

      assert Messages.channels() == ["email", "telegram"]
      assert Messages.parts("spec") == []

      assert {:error, :unknown_channel} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => "{{text}}"})
    end
  end

  describe "limits are per channel and part" do
    test "the same part name has a limit of its own on each channel" do
      assert Messages.limit("spec", "text") == 480
      assert Messages.limit("telegram", "text") == 3_500
      assert Messages.limit("email", "subject") == 200
      assert Messages.limit("email", "markdown") == 10_000
      assert Messages.limit("spec", "nope") == nil
      assert Messages.limit("nope", "text") == nil
    end

    test "481 characters are refused for spec, 3000 are accepted for Telegram" do
      assert {:error, {:too_long, "text"}} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => String.duplicate("a", 481)})

      assert {:ok, _} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => String.duplicate("a", 480)})

      assert {:ok, _} =
               Messages.save(owner(), "*", "telegram", "en", %{
                 "text" => String.duplicate("a", 3_000)
               })
    end
  end

  describe "saving and reading wording" do
    test "a saved wording is what for_message/3 answers, and a reset brings the default back" do
      assert Messages.for_message("*", "spec", "en") == %{}

      assert {:ok, _} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => "{{title}} {{url}}"})

      assert Messages.for_message("*", "spec", "en") == %{"text" => "{{title}} {{url}}"}
      assert Messages.for_message("*", "spec", "en-GB") == %{"text" => "{{title}} {{url}}"}
      assert Messages.for_message("*", "spec", "ru") == %{}

      assert Messages.entry("*", "spec", "en")["default_hash"] ==
               Messages.default_hash("spec", "en")

      assert :ok = Messages.reset(owner(), "*", "spec", "en")
      assert Messages.for_message("*", "spec", "en") == %{}
    end

    test "string and atom keys both count; checks of the spec apply" do
      assert {:ok, %{"text" => "{{text}}"}} =
               Messages.save(owner(), "*", "spec", "en", %{text: "{{text}}"})

      assert {:error, {:unknown_variables, ["quote"]}} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => "{{quote}}"})

      assert {:error, :raw_html} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => "{{{text}}}"})

      assert {:error, :empty} = Messages.save(owner(), "*", "spec", "en", %{"text" => " "})
      assert {:error, :empty} = Messages.save(owner(), "*", "spec", "en", %{"other" => "x"})
    end

    test "the editor starts from what the channel gives as its defaults" do
      assert Messages.default_parts("spec", "en") == %{"text" => "{{title}}: {{text}} {{url}}"}
      assert Messages.default_parts("raising", "en") == %{}
      assert Messages.default_hash("spec", "en") =~ ~r/\A[0-9a-f]{16}\z/
    end
  end

  describe "e-mail and Telegram are as they were" do
    test "default hashes are byte-identical to those taken before the change" do
      assert Messages.default_hash("email", "en") == "0103128ca024d72a"
      assert Messages.default_hash("telegram", "en") == "10140d41c53b0087"
      assert Messages.default_hash("email", "ru") == "4b993728b68cafbf"
      assert Messages.default_hash("telegram", "ru") == "07ffa4d538c75f48"
    end

    test "storage keys are unchanged" do
      assert {:ok, _} = Messages.save(owner(), "*", "telegram", "en", %{"text" => "{{text}}"})

      assert {:ok, _} =
               Messages.save(owner(), "*", "email", "en", %{"subject" => "S", "markdown" => "M"})

      assert PhoenixKit.Settings.get_json_setting("notification_message:*:telegram:en")["text"] ==
               "{{text}}"

      assert PhoenixKit.Settings.get_json_setting("notification_message:*:email:en")["subject"] ==
               "S"
    end
  end

  describe "a module that is switched off and on again" do
    test "its saved wording stays, is not used while off, and is back when on" do
      assert {:ok, _} = Messages.save(owner(), "*", "spec", "en", %{"text" => "{{text}}"})

      Application.put_env(:phoenix_kit, :test_channels_module,
        enabled: false,
        channels: [SpecChannel]
      )

      assert PhoenixKit.Settings.get_json_setting("notification_message:*:spec:en")["text"] ==
               "{{text}}"

      assert Messages.for_message("*", "spec", "en") == %{}
      refute "spec" in Messages.channels()

      Application.put_env(:phoenix_kit, :test_channels_module, channels: [SpecChannel])
      assert Messages.for_message("*", "spec", "en") == %{"text" => "{{text}}"}
      assert "spec" in Messages.channels()
    end
  end

  describe "one resolution of the channel" do
    test "for_message/3 looks the channel up once" do
      Process.delete(:spec_channel_spec_calls)
      Process.delete(:test_channels_enabled_calls)

      Messages.for_message("*", "spec", "en")

      assert Process.get(:spec_channel_spec_calls) == 1
      assert Process.get(:test_channels_enabled_calls) == 1
    end

    test "a save checks parts, limits and variables of the same spec" do
      tight = %{parts: ["text"], variables: ~w(title text url), limits: %{"text" => 5}}
      # The first answer is for `known_channel`, the second for the checks.
      Process.put(:spec_channel_specs, [SpecChannel.message_spec(), tight])

      assert {:error, {:too_long, "text"}} =
               Messages.save(owner(), "*", "spec", "en", %{"text" => "123456"})
    end

    test "a spec that changed under a save does not let a part through unchecked" do
      other = %{parts: ["other"], variables: [], limits: %{"other" => 5}}
      Process.put(:spec_channel_specs, [SpecChannel.message_spec(), other])

      assert {:error, :empty} = Messages.save(owner(), "*", "spec", "en", %{"text" => "hi"})
    end
  end
end
