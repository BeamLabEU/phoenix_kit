if Code.ensure_loaded?(Ueberauth) do
  defmodule PhoenixKit.SignInProvider.Facebook do
    @moduledoc false
    # PhoenixKit's own handler of the facebook sign-in.

    @behaviour PhoenixKit.SignInProvider.Handler

    alias PhoenixKit.Config
    alias PhoenixKit.SignInProvider.StrategyFlow
    alias PhoenixKit.Users.OAuthConfig

    @impl true
    def request(conn, context) do
      put_keys(context)
      StrategyFlow.request(conn, context, Ueberauth.Strategy.Facebook, options())
    end

    @impl true
    def callback(conn, context) do
      put_keys(context)
      StrategyFlow.callback(conn, context, Ueberauth.Strategy.Facebook, options())
    end

    defp options, do: OAuthConfig.strategy_options(:facebook)

    defp put_keys(%{credentials: %{app_id: id, app_secret: secret}}) do
      Config.UeberAuth.merge_provider_strategy_config(Ueberauth.Strategy.Facebook.OAuth,
        client_id: id,
        client_secret: secret
      )
    end
  end
end
