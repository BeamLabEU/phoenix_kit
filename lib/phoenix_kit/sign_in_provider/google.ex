if Code.ensure_loaded?(Ueberauth) do
  defmodule PhoenixKit.SignInProvider.Google do
    @moduledoc false
    # PhoenixKit's own handler of the google sign-in.

    @behaviour PhoenixKit.SignInProvider.Handler

    alias PhoenixKit.Config
    alias PhoenixKit.SignInProvider.StrategyFlow
    alias PhoenixKit.Users.OAuthConfig

    @impl true
    def request(conn, context) do
      put_keys(context)
      StrategyFlow.request(conn, context, Ueberauth.Strategy.Google, options())
    end

    @impl true
    def callback(conn, context) do
      put_keys(context)
      StrategyFlow.callback(conn, context, Ueberauth.Strategy.Google, options())
    end

    defp options, do: OAuthConfig.strategy_options(:google)

    defp put_keys(%{credentials: %{client_id: id, client_secret: secret}}) do
      Config.UeberAuth.merge_provider_strategy_config(Ueberauth.Strategy.Google.OAuth,
        client_id: id,
        client_secret: secret
      )
    end
  end
end
