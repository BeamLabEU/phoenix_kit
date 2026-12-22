defmodule PhoenixKit.AWS.SESRegionProbe do
  @moduledoc """
  Tries one key in every Amazon SES region and says what each one is.

  `run/2` first asks STS (`GetCallerIdentity`) whether the key is real at all,
  in every partition the probe list touches, each at its own endpoint, until one
  accepts the key: a key AWS rejects stops there, with no regional call. Then
  `PhoenixKit.AWS.SESAccount.get/2` runs in every region of
  `PhoenixKit.AWS.SESRegions`, eight at a time, each given eight seconds.

  The answer is one result per region, as `%{region: code, status: status,
  account: account, error: error}`, production regions first and the rest in the
  list's order. `account` is the `SESAccount` map, or `nil` when there is none;
  `error` is the `SESAccount` error code when there is no account, else `nil`. A status is

    * `:production` - out of the sandbox
    * `:sandbox` - production access is off
    * `:paused` - sending is disabled or the enforcement status is `SHUTDOWN`
      (an account under review, `PROBATION`, still sends: it keeps its status)
    * `:not_enabled` - AWS does not know the key in the region, once STS has
      accepted it: an opt-in region that is off for the account, or a key so new
      that IAM has not spread it yet
    * `:denied` - the key may not read SES there (no `ses:GetAccount`, no
      `ses:GetSendQuota`, or an organisation policy blocks the region)
    * `:no_answer` - a timeout, the network, or anything else unexpected

  A result whose `account.exact?` is false was inferred from the send quota
  alone (the key's policy has no `ses:GetAccount` yet).

  The key is a `PhoenixKit.AWS.KeyPair`, which does not print its secret, and the
  results hold none of it.
  """

  alias ExAws.STS
  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.Request
  alias PhoenixKit.AWS.SESAccount
  alias PhoenixKit.AWS.SESRegions

  @max_concurrency 8
  @timeout 8_000

  # AWS may answer a correct request with `SignatureDoesNotMatch` for a moment
  # after it rejected a bad signature from the same key (see
  # `Validators.request_send_quota/3`), which is the "fix the secret and press
  # again" flow. One more try, after this wait, before calling the key bad.
  @signature_retry_ms 1_000

  @retries [max_attempts: 2, base_backoff_in_ms: 10, max_backoff_in_ms: 1_000]
  @http_opts [recv_timeout: 5_000, connect_timeout: 5_000]

  @type status :: :production | :sandbox | :paused | :not_enabled | :denied | :no_answer
  @type result :: %{
          region: String.t(),
          status: status(),
          account: SESAccount.t() | nil,
          error: SESAccount.error() | nil
        }

  @doc """
  Probes every region (see the moduledoc).

  Answers `{:error, :invalid_credentials}` when AWS rejects the key,
  `{:error, :unavailable}` when STS could not be asked or did not answer.

  Options: `:timeout` is the time each region gets, and `:signature_retry_ms`
  the wait before STS is asked again after a rejected signature, both in
  milliseconds.
  """
  @spec run(KeyPair.t(), keyword()) ::
          {:ok, [result()]} | {:error, :invalid_credentials | :unavailable}
  def run(%KeyPair{} = keys, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @timeout)
    signature_retry = Keyword.get(opts, :signature_retry_ms, @signature_retry_ms)

    with :ok <- verify_key(keys, signature_retry) do
      results =
        SESRegions.codes()
        |> Task.async_stream(&probe_region(keys, &1),
          max_concurrency: @max_concurrency,
          timeout: timeout,
          on_timeout: :kill_task,
          ordered: true,
          zip_input_on_exit: true
        )
        |> Enum.map(&to_result/1)

      {:ok, Enum.sort_by(results, &rank(&1.status))}
    end
  end

  @doc "The status of an `SESAccount.get/2` answer."
  @spec status({:ok, SESAccount.t()} | {:error, SESAccount.error()}) :: status()
  def status({:ok, %{production?: production?} = account}) do
    cond do
      paused?(account) -> :paused
      production? -> :production
      true -> :sandbox
    end
  end

  def status({:error, :invalid_token}), do: :not_enabled
  def status({:error, :access_denied}), do: :denied
  def status({:error, _other}), do: :no_answer

  # --- internals ----------------------------------------------------------------

  # `EnforcementStatus` is HEALTHY, PROBATION or SHUTDOWN. Under PROBATION the
  # account is under review and still sends; only SHUTDOWN, or sending switched
  # off, is paused.
  defp paused?(%{sending_enabled?: false}), do: true
  defp paused?(%{enforcement: "SHUTDOWN"}), do: true
  defp paused?(_account), do: false

  # STS is partition-scoped: a key of another partition is unknown to an
  # endpoint (`InvalidClientTokenId`), which must not read as a bad key — a
  # GovCloud or China key refused by the commercial endpoint is perfectly
  # good in its own. Every partition the probe list touches is asked at its
  # own STS endpoint until one accepts the key; a signature AWS rejects twice
  # is a bad key wherever it was tried.
  defp verify_key(keys, signature_retry) do
    ask_partitions(keys, signature_retry, probe_partitions(), false)
  end

  defp ask_partitions(_keys, _retry, [], transport_error?) do
    if transport_error?, do: {:error, :unavailable}, else: {:error, :invalid_credentials}
  end

  defp ask_partitions(keys, retry, [partition | rest], transport_error?) do
    opts =
      KeyPair.to_opts(keys) ++
        [region: sts_region(partition), retries: @retries, http_opts: @http_opts]

    case request(STS.get_caller_identity(), opts) do
      {:ok, _response} ->
        :ok

      {:error, :bad_signature} ->
        Process.sleep(retry)
        confirm_key(keys, retry, opts, rest, transport_error?)

      {:error, :invalid_token} ->
        ask_partitions(keys, retry, rest, transport_error?)

      {:error, _other} ->
        ask_partitions(keys, retry, rest, true)
    end
  end

  # The second STS call in the same partition: a bad signature twice is a bad
  # key. Anything else continues with the partitions left.
  defp confirm_key(keys, retry, opts, rest, transport_error?) do
    case request(STS.get_caller_identity(), opts) do
      {:ok, _response} -> :ok
      {:error, :bad_signature} -> {:error, :invalid_credentials}
      {:error, :invalid_token} -> ask_partitions(keys, retry, rest, transport_error?)
      {:error, _other} -> ask_partitions(keys, retry, rest, true)
    end
  end

  # The partitions the probe list touches, in the list's order.
  defp probe_partitions do
    SESRegions.codes() |> Enum.map(&Region.partition/1) |> Enum.uniq()
  end

  # The STS endpoint of a partition is asked in one of its regions; the
  # commercial partition keeps us-east-1, as before.
  defp sts_region("aws"), do: "us-east-1"
  defp sts_region("aws-us-gov"), do: "us-gov-west-1"
  defp sts_region("aws-cn"), do: "cn-north-1"
  defp sts_region("aws-eusc"), do: "eusc-de-east-1"
  defp sts_region("aws-iso"), do: "us-iso-east-1"
  defp sts_region("aws-iso-b"), do: "us-isob-east-1"
  defp sts_region("aws-iso-f"), do: "us-isof-east-1"
  defp sts_region("aws-iso-e"), do: "eu-isoe-west-1"

  # Only the error code leaves: a response, or an exception, could carry the request.
  defp request(operation, opts) do
    case Request.request(operation, opts) do
      {:ok, response} -> {:ok, response}
      {:error, reason} -> {:error, SESAccount.error_code(reason)}
    end
  rescue
    _error -> {:error, :unreachable}
  catch
    :exit, _reason -> {:error, :unreachable}
  end

  defp probe_region(keys, region) do
    answer = SESAccount.get(keys, region)
    %{region: region, status: status(answer), account: account(answer), error: error(answer)}
  end

  defp account({:ok, account}), do: account
  defp account({:error, _code}), do: nil

  defp error({:ok, _account}), do: nil
  defp error({:error, code}), do: code

  defp to_result({:ok, result}), do: result

  defp to_result({:exit, {region, _reason}}),
    do: %{region: region, status: :no_answer, account: nil, error: :unreachable}

  defp rank(:production), do: 0
  defp rank(_status), do: 1
end
