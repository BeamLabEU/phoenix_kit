if Code.ensure_loaded?(Ueberauth) do
  defmodule PhoenixKit.SignInProvider.StrategyFlow do
    @moduledoc false
    # What PhoenixKit's own three handlers share: one run of an Ueberauth strategy, and its
    # answer as `PhoenixKit.SignInProvider.Handler` returns it.

    alias PhoenixKit.SignInProvider.Context
    alias PhoenixKit.Users.OAuth

    def request(conn, %Context{} = context, strategy, options) do
      Ueberauth.run_request(conn, context.provider, {strategy, paths(options, context)})
    end

    def callback(conn, %Context{} = context, strategy, options) do
      conn =
        Ueberauth.run_callback(conn, context.provider, {strategy, paths(options, context)})

      case conn.assigns do
        %{ueberauth_failure: failure} ->
          {:error, forget(conn), reason(conn, failure)}

        %{ueberauth_auth: auth} ->
          {:ok, forget(conn), OAuth.identity_from_auth(context.provider, auth)}
      end
    end

    # The strategy's answer holds the access token and the address, its failure the
    # provider's words; neither stays on a conn that goes on to be logged or crash.
    defp forget(conn),
      do: %{conn | assigns: Map.drop(conn.assigns, [:ueberauth_auth, :ueberauth_failure])}

    # Without `:callback_url` Ueberauth builds the address from the raw `Host` header.
    defp paths(options, context) do
      Keyword.merge(options,
        request_path: context.request_path,
        callback_path: context.callback_path,
        callback_url: context.callback_url
      )
    end

    # The strategy has checked `state` by now, so a mismatch is told first; only then is the
    # `error` of the address read.
    defp reason(conn, %{errors: errors}) do
      keys = Enum.map(errors, & &1.message_key)
      error = conn.params["error"]

      cond do
        "csrf_attack" in keys -> {:failed, "csrf_attack"}
        error == "access_denied" -> :cancelled
        is_binary(error) -> {:failed, error}
        true -> {:failed, code(List.first(keys))}
      end
    end

    # A token answer without `error` gives the strategy no key.
    defp code(key) when is_binary(key), do: key
    defp code(_key), do: "unknown"
  end
end
