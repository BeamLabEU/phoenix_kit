defmodule PhoenixKit.AWS.SESAccount do
  @moduledoc """
  What an Amazon SES account looks like in one region, read with a key.

  `get/2` asks the SES v2 API for `GetAccount` (production access, whether
  sending is enabled, the enforcement status, the quota) and for
  `ListEmailIdentities` (the identities that are verified, read up to five pages
  of a thousand; if there are more, `verified_truncated?` is true). It answers

      {:ok, %{production?: true, sending_enabled?: true, enforcement: "HEALTHY",
              max_24h: 50000.0, max_rate: 14.0, sent_24h: 3.0,
              verified: ["example.com"], verified_truncated?: false,
              verified_read?: true, exact?: true}}

  A key that may read the account but not list its identities gets the account's
  own answer with `verified: []` and `verified_read?: false`: an empty list then
  means "not read", not "none".

  A key whose policy predates `ses:GetAccount` and `ses:ListEmailIdentities` is
  refused on them. `get/2` then reads `GetSendQuota`, which every sending key
  has, and infers the rest from its shape: a quota of 200 a day at 1 a second is
  the sandbox. That answer says `exact?: false`, leaves `sending_enabled?` and
  `enforcement` as `nil` and `verified` empty (`verified_read?: false`).

  The failure is a code, never a sentence: `:access_denied`, `:invalid_token`
  (AWS refuses the key here — unknown, expired or refreshed), `:throttled`, `:unreachable`
  (timeout, network, a 5xx), `:bad_signature` (AWS rejected the signature),
  `:invalid_region` (the region is not a well-formed region code),
  `:unexpected_response` or `{:aws, code}`. The caller words it. Nothing here
  sleeps.

  Requests go through `PhoenixKit.AWS.Request`, so every SES region works. The
  retry and timeout options are the connection check's (`Validators.aws_ses/1`):
  all three retry keys are given because ExAws replaces the default list
  wholesale.
  """

  require Logger

  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.Request

  @retries [max_attempts: 2, base_backoff_in_ms: 10, max_backoff_in_ms: 1_000]
  @http_opts [recv_timeout: 5_000, connect_timeout: 5_000]

  # What SES gives a new account in the sandbox.
  @sandbox_quota {200.0, 1.0}

  # Identities are read a page at a time, up to this many pages; an account with
  # more is marked `verified_truncated?: true`.
  @identity_page_size 1_000
  @identity_max_pages 5

  @type error ::
          :access_denied
          | :invalid_token
          | :bad_signature
          | :throttled
          | :unreachable
          | :unexpected_response
          | :invalid_region
          | {:aws, String.t()}

  @type t :: %{
          production?: boolean(),
          sending_enabled?: boolean() | nil,
          enforcement: String.t() | nil,
          max_24h: number(),
          max_rate: number(),
          sent_24h: number(),
          verified: [String.t()],
          verified_truncated?: boolean(),
          verified_read?: boolean(),
          exact?: boolean()
        }

  @doc "The most identities read per region (`verified_truncated?` beyond it)."
  @spec max_identities() :: pos_integer()
  def max_identities, do: @identity_page_size * @identity_max_pages

  @doc "The account in `region`, read with `keys`. See the moduledoc."
  @spec get(KeyPair.t(), String.t()) :: {:ok, t()} | {:error, error()}
  def get(%KeyPair{} = keys, region) do
    if Region.valid?(region) do
      case request(keys, region, get_account()) do
        {:ok, account} -> with_identities(account, keys, region)
        {:error, :access_denied} -> from_send_quota(keys, region)
        {:error, _reason} = error -> error
      end
    else
      {:error, :invalid_region}
    end
  end

  @doc """
  The error code of an ExAws failure (see the moduledoc), without anything the
  request carried. Public for `PhoenixKit.AWS.SESRegionProbe`.
  """
  @spec error_code(term()) :: error()
  def error_code({:http_error, status, _body}) when is_integer(status) and status >= 500,
    do: :unreachable

  def error_code({:http_error, status, response}) when is_integer(status) do
    response |> aws_code() |> code_for(response_message(response), status)
  end

  # `ExAws.Request` has already read `__type` and `message` out of a JSON body.
  def error_code({type, message}) when is_binary(type) and is_binary(message),
    do: type |> normalize() |> code_for(message, nil)

  def error_code(_transport_error), do: :unreachable

  # --- requests ---------------------------------------------------------------

  defp get_account do
    %ExAws.Operation.JSON{http_method: :get, service: :ses, path: "/v2/email/account", data: ""}
  end

  defp list_identities(token) do
    params =
      %{"PageSize" => @identity_page_size}
      |> then(&if token, do: Map.put(&1, "NextToken", token), else: &1)

    %ExAws.Operation.JSON{
      http_method: :get,
      service: :ses,
      path: "/v2/email/identities",
      params: params,
      data: ""
    }
  end

  defp get_send_quota do
    %ExAws.Operation.Query{
      action: :get_send_quota,
      path: "/",
      params: %{"Action" => "GetSendQuota", "Version" => "2010-12-01"},
      service: :ses,
      parser: fn response, _action -> response end
    }
  end

  # The verified identities, a page at a time; `truncated?` when pages remain.
  defp fetch_identities(keys, region), do: fetch_identities(keys, region, nil, 1, [])

  defp fetch_identities(keys, region, token, page, acc) do
    with {:ok, body} <- request(keys, region, list_identities(token)) do
      acc = acc ++ verified(body)

      case body do
        %{"NextToken" => next} when is_binary(next) and next != "" ->
          if page < @identity_max_pages,
            do: fetch_identities(keys, region, next, page + 1, acc),
            else: {:ok, acc, true}

        _ ->
          {:ok, acc, false}
      end
    end
  end

  defp request(keys, region, operation) do
    opts =
      KeyPair.to_opts(keys) ++
        [region: region, retries: @retries, http_opts: @http_opts]

    case Request.request(operation, opts) do
      {:ok, response} -> {:ok, response}
      {:error, reason} -> {:error, error_code(reason)}
    end
  rescue
    # Only the exception's module is logged: its message could carry the request.
    error ->
      Logger.debug("SES account check failed: #{inspect(error.__struct__)}")
      {:error, :unreachable}
  catch
    # hackney reaches its pool through GenServer.call, which exits.
    :exit, _reason ->
      Logger.debug("SES account check exited")
      {:error, :unreachable}
  end

  # --- answers ----------------------------------------------------------------

  # The account was read. A key that may not list identities still gets the
  # account's own answer (production, paused, enforcement), without the domains:
  # falling back to the quota here would turn a paused account into "production,
  # probably".
  defp with_identities(account, keys, region) do
    case fetch_identities(keys, region) do
      {:ok, identities, truncated?} -> build(account, identities, truncated?, true)
      {:error, :access_denied} -> build(account, [], false, false)
      {:error, _reason} = error -> error
    end
  end

  defp build(%{"SendQuota" => %{} = quota} = account, identities, truncated?, read?)
       when is_list(identities) do
    {:ok,
     %{
       production?: account["ProductionAccessEnabled"] == true,
       # A missing field is not "paused": only an explicit false is.
       sending_enabled?: account["SendingEnabled"] != false,
       enforcement: string_or_nil(account["EnforcementStatus"]),
       max_24h: number(quota["Max24HourSend"]),
       max_rate: number(quota["MaxSendRate"]),
       sent_24h: number(quota["SentLast24Hours"]),
       verified: identities,
       verified_truncated?: truncated?,
       verified_read?: read?,
       exact?: true
     }}
  end

  defp build(_account, _identities, _truncated?, _read?), do: {:error, :unexpected_response}

  defp verified(%{"EmailIdentities" => identities}) when is_list(identities) do
    for %{"VerificationStatus" => "SUCCESS", "IdentityName" => name} <- identities,
        is_binary(name),
        do: name
  end

  defp verified(_identities), do: []

  defp from_send_quota(keys, region) do
    with {:ok, %{body: body}} <- request(keys, region, get_send_quota()),
         {:ok, max, rate, sent} <- parse_quota(body) do
      {:ok,
       %{
         production?: {max, rate} != @sandbox_quota,
         sending_enabled?: nil,
         enforcement: nil,
         max_24h: max,
         max_rate: rate,
         sent_24h: sent,
         verified: [],
         verified_truncated?: false,
         verified_read?: false,
         exact?: false
       }}
    else
      {:ok, _response} -> {:error, :unexpected_response}
      {:error, _reason} = error -> error
      :error -> {:error, :unexpected_response}
    end
  end

  defp parse_quota(body) when is_binary(body) do
    with {:ok, max} <- quota_tag(body, "Max24HourSend"),
         {:ok, rate} <- quota_tag(body, "MaxSendRate"),
         {:ok, sent} <- quota_tag(body, "SentLast24Hours") do
      {:ok, max, rate, sent}
    end
  end

  defp parse_quota(_body), do: :error

  defp quota_tag(body, tag) do
    with [_, text] <- Regex.run(~r{<#{tag}>([^<]+)</#{tag}>}, body),
         {value, _rest} <- Float.parse(String.trim(text)) do
      {:ok, value}
    else
      _ -> :error
    end
  end

  defp number(value) when is_number(value), do: value
  defp number(_value), do: 0

  defp string_or_nil(value) when is_binary(value), do: value
  defp string_or_nil(_value), do: nil

  # --- error codes ------------------------------------------------------------

  # The code of a v2 (REST JSON) answer is in the `x-amzn-ErrorType` header, the
  # body of a v1 or STS (XML) one carries `<Code>`, and a JSON body may carry
  # `__type` or `code`.
  # A Query (v1, STS) error has been parsed by ExAws into `%{code: ..., message: ...}`.
  defp aws_code(%{} = response) do
    normalize(Map.get(response, :code)) || header_code(Map.get(response, :headers)) ||
      body_code(Map.get(response, :body))
  end

  defp aws_code(body), do: body_code(body)

  defp header_code(headers) when is_list(headers) do
    Enum.find_value(headers, fn
      {name, value} when is_binary(name) and is_binary(value) ->
        if String.downcase(name) == "x-amzn-errortype", do: normalize(value)

      _ ->
        nil
    end)
  end

  defp header_code(_headers), do: nil

  defp body_code(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{} = json} -> normalize(json["__type"] || json["code"] || json["Code"])
      _ -> xml_code(body)
    end
  end

  defp body_code(_body), do: nil

  defp xml_code(body) do
    case Regex.run(~r{<Code>([^<]+)</Code>}, body) do
      [_, code] -> normalize(code)
      _ -> nil
    end
  end

  # "com.amazon.coral.service#AccessDeniedException:http://internal..." -> "AccessDeniedException"
  defp normalize(code) when is_binary(code) do
    code
    |> String.split(":", parts: 2)
    |> hd()
    |> String.split("#")
    |> List.last()
    |> String.trim()
  end

  defp normalize(_code), do: nil

  defp response_message(%{message: message}) when is_binary(message), do: message

  defp response_message(%{} = response) do
    with body when is_binary(body) <- Map.get(response, :body),
         {:ok, %{} = json} <- JSON.decode(body),
         message when is_binary(message) <- json["message"] || json["Message"] do
      message
    else
      _ -> nil
    end
  end

  defp response_message(_response), do: nil

  defp code_for(code, message, status) do
    cond do
      code in ~w(AccessDenied AccessDeniedException) ->
        :access_denied

      # The codes AWS answers for a key it refuses — the same list
      # `PhoenixKit.Integrations.Validators.interpret_ses_error/1` calls invalid
      # credentials, so one answer gets one verdict everywhere.
      code in ~w(InvalidClientTokenId UnrecognizedClientException InvalidAccessKeyId
                 ExpiredToken TokenRefreshRequired) ->
        :invalid_token

      code == "SignatureDoesNotMatch" ->
        :bad_signature

      code in ~w(Throttling ThrottlingException TooManyRequestsException) ->
        :throttled

      is_binary(code) and code != "" ->
        {:aws, safe(code)}

      # A 403 with no code in it: read the sentence.
      status == 403 ->
        from_message(message)

      true ->
        :unreachable
    end
  end

  defp from_message(message) when is_binary(message) do
    cond do
      message =~ "is not authorized to perform" -> :access_denied
      message =~ "security token included in the request is invalid" -> :invalid_token
      true -> :unreachable
    end
  end

  defp from_message(_message), do: :unreachable

  # A code goes on screen and into logs: keep it to what an AWS code looks like.
  defp safe(code), do: String.replace(code, ~r/[^A-Za-z0-9_.-]/, "") |> String.slice(0, 64)
end
