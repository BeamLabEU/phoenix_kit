defmodule PhoenixKit.SignInProvider.Handler do
  @moduledoc """
  The part of a sign-in that talks to a provider. PhoenixKit calls it from its own controller at
  `/users/auth/:provider`; the handler sends the browser away and reads the answer, and nothing
  else. It finds no account, signs nobody in and writes no session of PhoenixKit's.

  PhoenixKit calls a handler only after its own checks: the provider is switched on and has
  keys. It calls `c:request/2` for the first phase and `c:callback/2` when the browser returns.

  ## With an Ueberauth strategy

      def request(conn, context) do
        put_keys(context)
        Ueberauth.run_request(conn, context.provider, {Ueberauth.Strategy.Github, options(context)})
      end

      def callback(conn, context) do
        put_keys(context)

        conn =
          Ueberauth.run_callback(conn, context.provider, {Ueberauth.Strategy.Github, options(context)})

        case conn.assigns do
          %{ueberauth_failure: failure} -> {:error, forget(conn), reason(conn, failure)}
          %{ueberauth_auth: auth} -> {:ok, forget(conn), identity(auth)}
        end
      end

      # The strategy's answer holds the access token and the address.
      defp forget(conn),
        do: %{conn | assigns: Map.drop(conn.assigns, [:ueberauth_auth, :ueberauth_failure])}

      defp options(context) do
        [
          default_scope: "user:email",
          request_path: context.request_path,
          callback_path: context.callback_path,
          callback_url: context.callback_url
        ]
      end

      # Add the two keys to what is there. The entry can hold settings of the site or of a test.
      defp put_keys(%{credentials: %{client_id: id, client_secret: secret}}) do
        current = Application.get_env(:ueberauth, Ueberauth.Strategy.Github.OAuth, [])
        current = if Keyword.keyword?(current), do: current, else: []

        Application.put_env(
          :ueberauth,
          Ueberauth.Strategy.Github.OAuth,
          Keyword.merge(current, client_id: id, client_secret: secret)
        )
      end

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

      # A token answer without `error` gives the strategy no key, and may give no error at all.
      defp code(key) when is_binary(key), do: key
      defp code(_key), do: "unknown"

      # GitHub's rules; see "The identity" below.
      defp identity(auth) do
        verified? = verified_address?(auth)

        %PhoenixKit.Users.OAuth.Identity{
          # GitHub's id is a number, and stored links hold it as a string.
          provider_uid: to_string(auth.uid),
          email: auth.info.email,
          first_name: auth.info.first_name,
          last_name: auth.info.last_name,
          image: auth.info.image,
          access_token: auth.credentials.token,
          refresh_token: auth.credentials.refresh_token,
          token_expires_at:
            auth.credentials.expires_at && DateTime.from_unix!(auth.credentials.expires_at),
          # The strategy's `raw_info` as it is; PhoenixKit makes a map of the token in it.
          raw: auth.extra.raw_info,
          email_verified: verified?,
          vouches_for_address: verified?
        }
      end

      # The answer of `/user/emails` is in the raw user. Addresses are compared without case and
      # surrounding spaces.
      defp verified_address?(auth) do
        address = normalize(auth.info.email)
        listed = List.wrap(auth.extra.raw_info.user["emails"])

        is_binary(address) and
          Enum.any?(listed, fn entry ->
            is_map(entry) and normalize(entry["email"]) == address and
              entry["verified"] in [true, "true"]
          end)
      end

      defp normalize(email) when is_binary(email), do: email |> String.trim() |> String.downcase()
      defp normalize(_email), do: nil

  ## What a handler must do

    * Give the strategy `callback_url`, `request_path` and `callback_path` from the context.
      Without `callback_url` Ueberauth builds the return address from the `Host` header, which
      behind a proxy is not the site's.
    * Pass `context.provider` to Ueberauth as the provider's name: the cookie that holds the
      `state` is named after it.
    * Let the strategy check `state` before anything in the address is read, and never set
      `ignores_csrf_attack`.
    * Add the keys to the strategy's configuration before every run, as above; do not replace the
      entry, and do not pass the keys as strategy options, which end up in `conn.private`.
    * Keep the context out of the conn and the session.
    * Delete `ueberauth_auth` and `ueberauth_failure` from the conn's assigns before returning,
      after a success and after a failure: they hold the access token, the address and what the
      provider said.
    * Log no token, key or address, and no message of the provider or of an exception.

  ## What the two functions return

  `c:request/2` returns the conn with a redirect, a 3xx status and a `location` header
  (`Ueberauth.run_request/4` does that). Anything else is a failed sign-in.

  `c:callback/2` returns the conn **not sent and not halted**: PhoenixKit goes on with it. Any
  answer on a sent or halted conn is a failed sign-in.

  A handler that raises, throws or exits is a failed sign-in. The log gets the name of the
  exception and the top frames (module, function, arity, file, line), never a message or an
  argument.

  ## Why a sign-in failed

  Without a code from the provider a strategy answers `missing_code` whatever happened, so the
  handler looks in this order:

    1. the strategy found that `state` does not match (`message_key` `"csrf_attack"`) →
       `{:failed, "csrf_attack"}`;
    2. the address has `error`: `access_denied` → `:cancelled` (the person said no), any other
       string → `{:failed, error}`;
    3. otherwise the `message_key` of the strategy's error.

  Give a code, never a message: the message of a provider or a strategy can hold a token. The
  code goes to the log; PhoenixKit writes `unknown` for one that is not 1-64 letters, digits,
  `_`, `.` or `-`. The person sees a general message.

  ## The identity

  `PhoenixKit.Users.OAuth.Identity` says what the provider knows. PhoenixKit checks the whole
  struct before it writes anything; from the rest it decides which account this is.

    * `provider_uid` — the provider's **permanent** id of the person, as a string. It alone finds
      the account of a returning person, so it must be one the person cannot choose and the
      provider never gives to somebody else. Not a login name and not an address.
    * `email` — the address an account is found or made by; `nil` if the provider gives none,
      and the person is then told so.
    * `email_verified` — `true` only if the provider confirmed this address. It lets the person
      into an existing account with that address.
    * `vouches_for_address` — `true` only if what was confirmed is this very address and not the
      account as a whole. With `email_verified` it marks the address as proven.
    * `raw` — what the provider answered, stored with the link. Nothing is decided from it.

  For the providers PhoenixKit knows:

  | Provider | `email_verified` | `vouches_for_address` |
  |---|---|---|
  | GitHub | the list at `/user/emails` has this very address with `verified: true` | the same condition |
  | Google | `auth.extra.raw_info.user["email_verified"]` or `auth.extra.raw_info[:email_verified]` is `true` or `"true"` | the same |
  | Facebook | `auth.extra.raw_info.user["verified"]` is `true` or `"true"` | always `false` |

  Strategy options PhoenixKit runs them with: GitHub `default_scope: "user:email"` (without it
  GitHub does not say whether an address is verified), Google `allow_unverified_email: true`
  (without it an unverified address is not reported at all, and PhoenixKit could neither open a
  new account with it nor say why an existing one is refused), Facebook none.

  PhoenixKit cannot check any of this: not the answer's authenticity, not the `state`, not the
  two flags, not that the id is permanent. A handler is trusted as PhoenixKit itself is.
  """

  alias PhoenixKit.SignInProvider.Context
  alias PhoenixKit.Users.OAuth.Identity

  @doc "Sends the browser to the provider."
  @callback request(Plug.Conn.t(), Context.t()) :: Plug.Conn.t()

  @doc "Reads what the provider answered when the browser came back."
  @callback callback(Plug.Conn.t(), Context.t()) ::
              {:ok, Plug.Conn.t(), Identity.t()}
              | {:error, Plug.Conn.t(), :cancelled | {:failed, code :: String.t()}}
end
