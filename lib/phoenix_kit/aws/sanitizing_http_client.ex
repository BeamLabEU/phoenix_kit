defmodule PhoenixKit.AWS.SanitizingHttpClient do
  @moduledoc """
  An `ExAws.Request.HttpClient` that hands every request to an HTTP client and
  keeps only an atom as the reason of a failed one.

  `PhoenixKit.AWS.IamProvisioner` names it for its IAM and STS calls. ExAws writes
  a warning ("ExAws: HTTP ERROR: ", then `inspect(reason)`, then the URL) for every
  transport error, whatever `debug_requests` says, and the reason also goes to
  the request's telemetry event. A client can put part of the response in that
  reason: hackney answers `{:error, {:closed, partial_body}}` when the server
  cuts a body short, and the body of `CreateAccessKey` holds the new secret.
  An atom reason (`:timeout`, `:econnrefused`, `:closed`) passes, as a fresh
  `%{reason: reason}` (nothing else the client put in the error); anything else
  becomes `:transport_error`. A response, whatever its status, is passed on as it
  is: ExAws does not log those.

  The client it hands the request to is the one named in the `:delegate` HTTP
  option (the caller puts there what ExAws would use for the service: the
  service's own `http_client`, else the common one). Without it, or when it names
  this module, the common `config :ex_aws, http_client:` is used, and Hackney if
  that names this module too or is not set.
  """

  @behaviour ExAws.Request.HttpClient

  @impl ExAws.Request.HttpClient
  def request(method, url, body, headers, http_opts) do
    {delegate, http_opts} = Keyword.pop(http_opts, :delegate)
    client = client(delegate)

    method
    |> client.request(url, body, headers, http_opts)
    |> sanitize()
  end

  defp client(delegate) when is_atom(delegate) and delegate not in [nil, __MODULE__],
    do: delegate

  defp client(_delegate) do
    case Application.get_env(:ex_aws, :http_client) do
      client when is_atom(client) and client not in [nil, __MODULE__] -> client
      _other -> ExAws.Request.Hackney
    end
  end

  defp sanitize({:error, %{reason: reason}}) when is_atom(reason),
    do: {:error, %{reason: reason}}

  defp sanitize({:error, _reason}), do: {:error, %{reason: :transport_error}}
  defp sanitize(result), do: result
end
