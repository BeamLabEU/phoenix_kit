defmodule PhoenixKitWeb.Live.Integrations.SESSetupScriptState do
  @moduledoc """
  The state of the Amazon SES CloudShell script on a connection form, shared by
  `Live.Settings.IntegrationForm` and `Live.Integrations.MyIntegrationForm`.

  Assigns:

    * `:ses_user_name` - what the reader typed in the script's IAM user name
      input, as typed, or `nil` while they have not touched it (the input then
      shows the proposed name). Only `user_name_changed/2` sets it. It is not a
      secret, so it is rendered back, which keeps it through every re-render.
    * `:ses_connection_name` - the connection name a new connection's form told the
      server (a region change carries it, and so does leaving the name input), for
      the proposed IAM user name: a new form does not tell the server the name as
      it is typed. Neither assign is reset by `init/1` once set, so both survive
      the page moving from the new form to the saved connection after Create.

  `instructions_attrs/6` turns them, the region and the scope into the attributes
  `IntegrationsUI.setup_instructions/1` takes for the script. The IAM user name
  used is the typed one only when `PhoenixKit.AWS.SetupScript.valid_user_name?/1`
  accepts it, the proposed one otherwise; the script is not made without a valid
  region (system) and never holds a key: it only creates the user that makes one
  in the reader's own CloudShell.
  """

  import Phoenix.Component, only: [assign: 3]

  alias PhoenixKit.AWS.InfrastructureSetup
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.SetupScript
  alias PhoenixKit.Utils.Routes

  @type socket :: Phoenix.LiveView.Socket.t()

  # More than any name is worth: a typed value is kept as it is, so it is bounded.
  @max_typed 200

  @doc """
  Starts the state: nothing typed, no connection name remembered. A form that
  already has the state keeps it (`handle_params` runs again when Create moves the
  page to the saved connection, and what the reader typed must go with them).
  """
  @spec init(socket()) :: socket()
  def init(socket) do
    socket
    |> keep(:ses_user_name)
    |> keep(:ses_connection_name)
  end

  defp keep(socket, key), do: assign(socket, key, Map.get(socket.assigns, key))

  @doc """
  Forgets what was typed: the reader went back to the list of providers, and the
  next form starts empty, so its script must not propose a name made from the
  one typed before.
  """
  @spec reset(socket()) :: socket()
  def reset(socket) do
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
  The region select changed: on a new connection (no saved name), remember the
  connection name the event carried (the event is the whole form; nothing else of
  it is read), so the proposed IAM user name follows it. Only a name is taken,
  never a blank.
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
  The connection name input lost focus on a new connection. The event is the
  input's own `value` and nothing else (`phx-blur` on an input sends that
  element's value, not the form), and only that key is read.
  """
  @spec connection_name_blurred(socket(), map()) :: socket()
  def connection_name_blurred(socket, %{"value" => name}),
    do: remember_connection_name(socket, %{"name" => name})

  def connection_name_blurred(socket, _params), do: socket

  @doc """
  The connection name the proposed IAM user name is made from: the saved one, else
  the last one remembered (a blur, a region change, a Test or a refused Create all
  remember it), else the typed one the form holds.

  The remembered one comes first: the form's own copy is written only by Test and
  a refused Create, so after either of them a rename would otherwise never reach
  the proposal, and the saved page would then propose another name than the one
  the script was run with.
  """
  @spec connection_name(String.t() | nil, String.t() | nil, String.t() | nil) :: String.t() | nil
  def connection_name(saved, new, remembered) do
    Enum.find([saved, remembered, new], &(is_binary(&1) and String.trim(&1) != ""))
  end

  @doc """
  The attributes of `setup_instructions/1` for the script of `provider`: the script
  itself (`nil` while a system connection has no valid region), the command that
  swaps the setup policy for the running one (system only), what the name input
  shows, the proposed name (its placeholder), when the typed name is not
  allowed the name used instead, and the resource names (`:names`, system only,
  read from the project title once) that every policy of the panel is built with.

  `saved_key_id` is the Access Key ID the saved connection holds, `nil` on a new
  one. With it (and a valid region) the swap command finds the IAM user from the
  key, so it reaches the right user whatever name the script was run with; without
  it the command names the user the script uses.

  Any provider but Amazon SES: no attributes.
  """
  @spec instructions_attrs(
          map() | nil,
          :system | :personal,
          String.t() | nil,
          String.t() | nil,
          String.t() | nil,
          String.t() | nil
        ) :: keyword()
  def instructions_attrs(%{key: "aws_ses"}, scope, region, connection_name, typed, saved_key_id) do
    default = default_user_name(connection_name)
    used = SetupScript.user_name(typed, default)
    names = names(scope)

    [
      script: script(scope, user_name: used, region: region, names: names),
      swap: swap(scope, region, used, saved_key_id, names),
      names: names,
      user_name: typed || default,
      user_name_default: default,
      user_name_fallback: fallback(typed, used)
    ]
  end

  def instructions_attrs(_provider, _scope, _region, _connection_name, _typed, _saved_key_id),
    do: []

  @doc "The IAM user name proposed for a connection called `connection_name` on this site."
  @spec default_user_name(String.t() | nil) :: String.t()
  def default_user_name(connection_name),
    do: SetupScript.default_user_name(site_host(), connection_name)

  # The names the setup policy gives the resources, read once for the panel: the
  # script, the swap command and the policies under the tabs all take them, and
  # none of them reads the project title again. Only a system connection has them.
  defp names(:system), do: InfrastructureSetup.resource_names(InfrastructureSetup.project_name())
  defp names(:personal), do: nil

  defp script(:system, opts) do
    if Region.valid?(opts[:region]), do: SetupScript.cloudshell(:system, opts)
  end

  defp script(:personal, opts), do: SetupScript.cloudshell(:personal, opts)

  defp swap(:system, region, used, saved_key_id, names) do
    if Region.valid?(region) do
      who =
        if SetupScript.valid_access_key_id?(saved_key_id),
          do: [access_key_id: saved_key_id],
          else: [user_name: used]

      SetupScript.running_policy_command([region: region, names: names] ++ who)
    end
  end

  defp swap(:personal, _region, _used, _saved_key_id, _names), do: nil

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
