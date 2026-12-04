defmodule PhoenixKit.Test.AwsHttpRecorder do
  @moduledoc """
  An `ExAws.Request.HttpClient` for tests: no request leaves the node. Each one
  is sent to the test process as `{:aws_http, method, url, headers, body}` and
  answered by the `responder` given to `install/1` (a function of
  `{method, url, headers, body}` returning `{status, body}` or
  `{status, body, response_headers}`, or `{:error, reason}` for a connection that
  failed, as a client reports it; the default answers 200 with an empty body).

  `install/1` sets it as `config :ex_aws, http_client:` and undoes that when the
  test ends, so such a test must not be `async`.
  """
  @behaviour ExAws.Request.HttpClient

  import ExUnit.Callbacks, only: [on_exit: 1]

  @env_key :aws_http_recorder

  @doc "Routes every ExAws request of the running test through the recorder."
  def install(responder \\ fn _request -> {200, ""} end) do
    previous_client = Application.fetch_env(:ex_aws, :http_client)
    Application.put_env(:ex_aws, :http_client, __MODULE__)
    Application.put_env(:phoenix_kit, @env_key, %{pid: self(), responder: responder})

    on_exit(fn ->
      Application.delete_env(:phoenix_kit, @env_key)

      case previous_client do
        {:ok, client} -> Application.put_env(:ex_aws, :http_client, client)
        :error -> Application.delete_env(:ex_aws, :http_client)
      end
    end)
  end

  @impl ExAws.Request.HttpClient
  def request(method, url, body, headers, _http_opts) do
    %{pid: pid, responder: responder} = Application.fetch_env!(:phoenix_kit, @env_key)
    send(pid, {:aws_http, method, url, headers, body})

    case responder.({method, url, headers, body}) do
      {:error, reason} ->
        {:error, %{reason: reason}}

      {status, response_body} ->
        {:ok, %{status_code: status, headers: [], body: response_body}}

      {status, response_body, response_headers} ->
        {:ok, %{status_code: status, headers: response_headers, body: response_body}}
    end
  end
end
