defmodule PhoenixKit.SignInProvider.Context do
  @moduledoc """
  What PhoenixKit hands a `PhoenixKit.SignInProvider.Handler`, built the same way for both
  phases of a sign-in.

  | Field | Value |
  |---|---|
  | `provider` | the provider's name as it is in the address, a string (`"github"`) |
  | `request_path` | the path of the first phase, without the router's mount point |
  | `callback_path` | the path of the return, without the router's mount point |
  | `callback_url` | the full address of the return, with the mount point |
  | `credentials` | the keys as stored, by the names of the provider: `%{client_id:, client_secret:}`, for Facebook `%{app_id:, app_secret:}` |

  `inspect/1` leaves the keys out. Keep it that way: do not log the map, and do not put the
  context into the conn or the session.
  """

  alias PhoenixKit.Config
  alias PhoenixKit.Settings
  alias PhoenixKitWeb.Plugs.EnsureOAuthScheme

  @derive {Inspect, except: [:credentials]}
  @enforce_keys [:provider, :request_path, :callback_path, :callback_url, :credentials]
  defstruct [:provider, :request_path, :callback_path, :callback_url, :credentials]

  @type t :: %__MODULE__{
          provider: String.t(),
          request_path: String.t(),
          callback_path: String.t(),
          callback_url: String.t(),
          credentials: %{atom() => String.t()}
        }

  @doc false
  # For a conn that went through `EnsureOAuthScheme`. The keys are read from the database.
  def new(%Plug.Conn{} = conn, %PhoenixKit.SignInProvider{id: id}) do
    request_path = "#{Config.UeberAuth.get_base_path()}/#{id}"
    callback_path = "#{request_path}/callback"

    %__MODULE__{
      provider: Atom.to_string(id),
      request_path: request_path,
      callback_path: callback_path,
      callback_url:
        EnsureOAuthScheme.callback_url(
          conn,
          Path.join(["/" | conn.script_name] ++ [callback_path])
        ),
      credentials: Settings.get_oauth_credentials_direct(id)
    }
  end
end
