defmodule PhoenixKitWeb.Live.Integrations.SESSetupScriptState do
  @moduledoc """
  The state of the Amazon SES CloudShell script on a connection form, shared by
  `Live.Settings.IntegrationForm` and `Live.Integrations.MyIntegrationForm`.

  Assigns:

    * `:ses_user_name` - what the reader typed in the script's IAM user name
      input, as typed, or `nil` while they have not touched it (the input then
      shows the proposed name). Only `user_name_changed/2` sets it. It is not a
      secret, so it is rendered back, which keeps it through every re-render.
    * `:ses_connection_name` - the connection name a region change carried on a
      new connection, for the proposed IAM user name (a new form does not tell
      the server the name as it is typed).

  `instructions_attrs/5` turns them, the region and the scope into the attributes
  `IntegrationsUI.setup_instructions/1` takes for the script. The IAM user name
  used is the typed one only when `PhoenixKit.AWS.SetupScript.valid_user_name?/1`
  accepts it, the proposed one otherwise; the script is not made without a valid
  region (system) and never holds a key: it only creates the user that makes one
  in the reader's own CloudShell.
  """

  import Phoenix.Component, only: [assign: 3]

  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.SetupScript
  alias PhoenixKit.Utils.Routes

  @type socket :: Phoenix.LiveView.Socket.t()

  # More than any name is worth: a typed value is kept as it is, so it is bounded.
  @max_typed 200

  @doc "Starts the state: nothing typed, no connection name remembered."
  @spec init(socket()) :: socket()
  def init(socket) do
    socket
    |> assign(:ses_user_name, nil)
    |> assign(:ses_connection_name, nil)
  end

  @doc "The IAM user name input changed. Only `user_name` is read from `params`."
  @spec user_name_changed(socket(), map()) :: socket()
  def user_name_changed(socket, %{"user_name" => typed}) when is_binary(typed),
    do: assign(socket, :ses_user_name, String.slice(typed, 0, @max_typed))

  def user_name_changed(socket, _params), do: socket

  @doc """
  The region select changed: on a new connection (no saved name), remember the connection name
  the event carried (the event is the whole form; nothing else of it is read), so
  the proposed IAM user name follows it. Only a name is taken, never a blank.
  """
  @spec remember_connection_name(socket(), map()) :: socket()
  def remember_connection_name(%{assigns: %{name: nil}} = socket, %{"name" => name})
      when is_binary(name) do
    case String.trim(name) do
      "" -> socket
      trimmed -> assign(socket, :ses_connection_name, String.slice(trimmed, 0, @max_typed))
    end
  end

  def remember_connection_name(socket, _params), do: socket

  @doc """
  The connection name the proposed IAM user name is made from: the saved one, else
  the typed one the server knows, else the one a region change carried.
  """
  @spec connection_name(String.t() | nil, String.t() | nil, String.t() | nil) :: String.t() | nil
  def connection_name(saved, new, remembered) do
    Enum.find([saved, new, remembered], &(is_binary(&1) and String.trim(&1) != ""))
  end

  @doc """
  The attributes of `setup_instructions/1` for the script of `provider`: the script
  itself (`nil` while a system connection has no valid region), the command that
  swaps the setup policy for the running one (system only), what the name input
  shows and, when the typed name is not allowed, the name used instead.

  Any provider but Amazon SES: no attributes.
  """
  @spec instructions_attrs(
          map() | nil,
          :system | :personal,
          String.t() | nil,
          String.t() | nil,
          String.t() | nil
        ) :: keyword()
  def instructions_attrs(%{key: "aws_ses"}, scope, region, connection_name, typed) do
    default = SetupScript.default_user_name(site_host(), connection_name)
    used = SetupScript.user_name(typed, default)
    opts = [user_name: used, region: region]

    [
      script: script(scope, opts),
      swap: if(scope == :system and Region.valid?(region), do: swap(opts)),
      user_name: typed || default,
      user_name_fallback: fallback(typed, used)
    ]
  end

  def instructions_attrs(_provider, _scope, _region, _connection_name, _typed), do: []

  defp script(:system, opts) do
    if Region.valid?(opts[:region]), do: SetupScript.cloudshell(:system, opts)
  end

  defp script(:personal, opts), do: SetupScript.cloudshell(:personal, opts)

  defp swap(opts), do: SetupScript.running_policy_command(opts)

  # The typed name was refused (not blank, not allowed): say which one is used.
  defp fallback(typed, used) when is_binary(typed) do
    trimmed = String.trim(typed)
    if trimmed != "" and trimmed != used, do: used
  end

  defp fallback(_typed, _used), do: nil

  defp site_host do
    case URI.parse(Routes.cached_base_url()).host do
      host when is_binary(host) and host != "" -> host
      _ -> nil
    end
  end
end
