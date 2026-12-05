defmodule PhoenixKit.AWS.SanitizingHttpClient do
  @moduledoc """
  An `ExAws.Request.HttpClient` that hands every request to the HTTP client the
  application configured (`config :ex_aws, http_client:`, Hackney by default) and
  keeps only an atom as the reason of a failed one.

  `PhoenixKit.AWS.IamProvisioner` names it for its IAM and STS calls. ExAws writes
  a warning ("ExAws: HTTP ERROR: ", then `inspect(reason)`, then the URL) for every
  transport error, whatever `debug_requests` says, and the reason also goes to
  the request's telemetry event. A client can put part of the response in that
  reason: hackney answers `{:error, {:closed, partial_body}}` when the server
  cuts a body short, and the body of `CreateAccessKey` holds the new secret.
  An atom reason (`:timeout`, `:econnrefused`, `:closed`) passes; anything else
  becomes `:transport_error`. A response, whatever its status, is passed on as it
  is: ExAws does not log those.
  """

  @behaviour ExAws.Request.HttpClient

  @impl ExAws.Request.HttpClient
  def request(method, url, body, headers, http_opts) do
    client = Application.get_env(:ex_aws, :http_client, ExAws.Request.Hackney)

    method
    |> client.request(url, body, headers, http_opts)
    |> sanitize()
  end

  defp sanitize({:error, %{reason: reason}} = error) when is_atom(reason), do: error
  defp sanitize({:error, _reason}), do: {:error, %{reason: :transport_error}}
  defp sanitize(result), do: result
end
