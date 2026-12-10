defmodule PhoenixKit.Test.SpecChannel do
  @moduledoc """
  A notification channel that describes its own editable wording (key `"spec"`,
  one part `"text"` of at most 480 characters), for the Messages tests. Every
  `deliver/2` is reported to the process named by
  `Application.get_env(:phoenix_kit, :spec_channel_listener)`.
  """

  @behaviour PhoenixKit.Notifications.Channel

  @impl true
  def key, do: "spec"

  @impl true
  def label, do: "Spec channel"

  @impl true
  def icon, do: "hero-chat-bubble-left"

  @impl true
  def configured?(_user_uuid, _config), do: true

  @impl true
  def deliver(envelope, _config) do
    case Application.get_env(:phoenix_kit, :spec_channel_listener) do
      pid when is_pid(pid) -> send(pid, {:spec_delivered, envelope})
      _ -> :ok
    end

    :ok
  end

  @impl true
  def connect_path, do: "/spec/connect"

  @impl true
  # A test may queue what the next calls answer, in its own process:
  # `Process.put(:spec_channel_specs, [spec, ...])` (one per `message_spec/0`
  # call, the normal spec after that) and `Process.put(:spec_channel_defaults, term)`.
  # The calls of `message_spec/0` are counted in `:spec_channel_spec_calls`.
  def message_spec do
    Process.put(:spec_channel_spec_calls, (Process.get(:spec_channel_spec_calls) || 0) + 1)

    case Process.get(:spec_channel_specs) do
      [spec | rest] ->
        Process.put(:spec_channel_specs, rest)
        spec

      _ ->
        %{
          parts: ["text"],
          variables: ~w(title text url),
          limits: %{"text" => 480}
        }
    end
  end

  @impl true
  def message_defaults(_locale) do
    case Process.get(:spec_channel_defaults, :unset) do
      :unset -> %{"text" => "{{title}}: {{text}} {{url}}"}
      defaults -> defaults
    end
  end

  @impl true
  def message_preview(parts, envelope, _locale) do
    "PREVIEW " <> (parts["text"] || "") <> " / " <> (envelope.text || "")
  end

  @impl true
  def message_note(parts, _locale), do: "NOTE #{String.length(parts["text"] || "")} characters"
end
