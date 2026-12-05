defmodule PhoenixKit.AWS.IamProvisioner do
  @moduledoc """
  Makes the IAM user and the access key of an Amazon SES connection with a
  temporary admin key (the form of the "Temporary admin key" way on the system
  connection form), and deletes that admin key afterwards.

  `provision/2` takes a `PhoenixKit.AWS.AdminCredentials`, in the same order the
  CloudShell script (`PhoenixKit.AWS.SetupScript`) works in:

    1. STS `GetCallerIdentity`: a key AWS rejects stops here (`:invalid_admin_key`),
       and so does the root user's (`:root_key`). The IAM user name in the ARN is
       kept, for the link that deletes the user afterwards.
    2. IAM `GetUser`: absent, `CreateUser` with the tag `created-by=phoenix_kit`;
       present, `ListUserTags`, and without that tag it stops (`:foreign_user`).
    3. `PutUserPolicy`: the setup policy of the region (`PhoenixKit.AWS.IamPolicy`),
       named as the script names it. On a user made a moment before, IAM may answer
       `NoSuchEntity` for a while, so it is asked again, twice at most.
    4. `ListAccessKeys`: two keys already stops (`:two_keys`).
    5. `CreateAccessKey`, **one attempt**: ExAws retries a 5xx up to ten times by
       default, and a retry of a call whose answer was lost would make a second
       key.

  The answer is `{:ok, %{key: %PhoenixKit.AWS.IssuedKey{}, user_name:,
  user_created?:, admin_user:}}` (`admin_user` is the IAM user the admin key
  belongs to, or `nil`), or `{:error, code}` with a fixed code:
  `:invalid_admin_key`, `:root_key`, `{:access_denied, "iam:Action"}`,
  `:foreign_user`, `:two_keys`, `{:aws_error, code}`, `:unreachable`,
  `:invalid_region`, `:invalid_user_name` or `:unexpected`.

  ## What does not leave

  This module inspects and logs no AWS response, request or exception, and puts
  none in an error: a code is read out of the body and checked against a pattern,
  and that is all that comes back. Both public functions are total: whatever raises,
  exits or throws inside becomes `{:error, :unexpected}` without the term. Requests
  go out with ExAws's request log (`debug_requests`) off, under a private telemetry
  event (so a host's handler of ExAws's default event never receives an IAM response
  body, and the new secret is in one), and through
  `PhoenixKit.AWS.SanitizingHttpClient`: ExAws logs the reason of a transport error
  at warning level whatever the options say, and an HTTP client may put a cut-short
  answer in it. That module keeps an atom reason and nothing else.
  """

  alias PhoenixKit.AWS.AdminCredentials
  alias PhoenixKit.AWS.IamPolicy
  alias PhoenixKit.AWS.IssuedKey
  alias PhoenixKit.AWS.KeyPair
  alias PhoenixKit.AWS.Region
  alias PhoenixKit.AWS.Request
  alias PhoenixKit.AWS.SanitizingHttpClient
  alias PhoenixKit.AWS.SESAccount
  alias PhoenixKit.AWS.SetupScript

  @iam_version "2010-05-08"
  @sts_version "2011-06-15"

  # Private on purpose (see the moduledoc).
  @telemetry_event [:phoenix_kit, :aws, :iam, :request]

  @tag_key "created-by"
  @tag_value "phoenix_kit"

  # ExAws replaces the default list wholesale: all three keys are given.
  @read_retries [max_attempts: 2, base_backoff_in_ms: 10, max_backoff_in_ms: 1_000]
  @one_attempt [max_attempts: 1, base_backoff_in_ms: 10, max_backoff_in_ms: 1_000]
  @http_opts [recv_timeout: 10_000, connect_timeout: 5_000]

  # IAM is eventually consistent: a user made a moment ago may be unknown to the
  # next call for a second or two.
  @policy_retries 2
  @policy_retry_delay 1_000

  # What AWS answers for a key it does not know, or no longer knows.
  @invalid_key_codes ~w(InvalidClientTokenId InvalidAccessKeyId SignatureDoesNotMatch
    IncompleteSignature MissingAuthenticationToken ExpiredToken ExpiredTokenException
    UnrecognizedClientException)
  @denied_codes ~w(AccessDenied AccessDeniedException UnauthorizedOperation)

  # New keys take seconds to reach every IAM and SES endpoint: 1 + 2 + 4 + 8 = 15 s.
  @default_delays [1_000, 2_000, 4_000, 8_000]
  # What a not-yet-known key looks like from `SESAccount.get/2`.
  @lag_errors [:invalid_token, :bad_signature, :access_denied, :unreachable, :throttled]

  @type error ::
          :invalid_admin_key
          | :root_key
          | {:access_denied, String.t()}
          | :foreign_user
          | :two_keys
          | {:aws_error, String.t()}
          | :unreachable
          | :invalid_region
          | :invalid_user_name
          | :unexpected

  @type provisioned :: %{
          key: IssuedKey.t(),
          user_name: String.t(),
          user_created?: boolean(),
          admin_user: String.t() | nil
        }

  @doc "The private telemetry event of the requests (no handler is attached to it by default)."
  @spec telemetry_event() :: [atom()]
  def telemetry_event, do: @telemetry_event

  @doc """
  Makes the user and the key (see the moduledoc).

  Options: `:region` (valid, the setup policy names resources in it), `:user_name`
  (valid, `PhoenixKit.AWS.SetupScript.valid_user_name?/1`), `:names` (the
  resource names a finished setup saved, as for `PhoenixKit.AWS.IamPolicy`) and
  `:policy_retry_delay` (milliseconds between the tries of `PutUserPolicy` on a
  user just made, default 1000).
  """
  @spec provision(AdminCredentials.t(), keyword()) :: {:ok, provisioned()} | {:error, error()}
  def provision(%AdminCredentials{} = admin, opts) do
    region = Keyword.get(opts, :region)
    user_name = Keyword.get(opts, :user_name)

    cond do
      # IAM and STS are asked in the commercial partition, and the caller's ARN
      # is read as one of it: a GovCloud or China region is not served here.
      not Region.commercial?(region) -> {:error, :invalid_region}
      not SetupScript.valid_user_name?(user_name) -> {:error, :invalid_user_name}
      not AdminCredentials.valid?(admin) -> {:error, :invalid_admin_key}
      true -> run(admin, region, user_name, opts)
    end
  rescue
    _error -> {:error, :unexpected}
  catch
    _kind, _reason -> {:error, :unexpected}
  end

  @doc """
  Deletes the admin key itself, signed by it (`iam:DeleteAccessKey` with no user
  name: IAM takes the user of the key that signs). It stops working at once.
  `{:error, :admin_key_not_deleted}` for any failure; it is not tried again.
  """
  @spec delete_admin_key(AdminCredentials.t()) :: :ok | {:error, :admin_key_not_deleted}
  def delete_admin_key(%AdminCredentials{} = admin) do
    operation = iam(:delete_access_key, %{"AccessKeyId" => admin.access_key_id})

    case call(admin, operation, @one_attempt, "iam:DeleteAccessKey") do
      {:ok, _body} -> :ok
      {:error, _code} -> {:error, :admin_key_not_deleted}
    end
  rescue
    _error -> {:error, :admin_key_not_deleted}
  catch
    _kind, _reason -> {:error, :admin_key_not_deleted}
  end

  @doc """
  Deletes the key `provision/2` made, signed by the admin key (`iam:DeleteAccessKey`
  with the user's name). For a run whose page went away before the key could be
  saved: nobody holds its secret. `{:error, :key_not_deleted}` for any failure; it
  is not tried again.
  """
  @spec delete_issued_key(AdminCredentials.t(), IssuedKey.t(), String.t()) ::
          :ok | {:error, :key_not_deleted}
  def delete_issued_key(%AdminCredentials{} = admin, %IssuedKey{} = key, user_name) do
    operation =
      iam(:delete_access_key, %{"UserName" => user_name, "AccessKeyId" => key.access_key_id})

    case call(admin, operation, @one_attempt, "iam:DeleteAccessKey") do
      {:ok, _body} -> :ok
      {:error, _code} -> {:error, :key_not_deleted}
    end
  rescue
    _error -> {:error, :key_not_deleted}
  catch
    _kind, _reason -> {:error, :key_not_deleted}
  end

  @doc """
  Waits until the new key is known to SES in `region`: it asks
  `PhoenixKit.AWS.SESAccount.get/2` and, while AWS does not know the key yet,
  asks again after each of the delays (milliseconds, default 1, 2, 4 and 8
  seconds). `:ready` when SES answers, `:not_ready` when the delays run out.
  """
  @spec await_key(KeyPair.t(), String.t(), keyword()) :: :ready | :not_ready
  def await_key(%KeyPair{} = keys, region, opts \\ []) do
    await(keys, region, Keyword.get(opts, :delays, @default_delays))
  rescue
    _error -> :not_ready
  catch
    _kind, _reason -> :not_ready
  end

  defp await(keys, region, delays) do
    case SESAccount.get(keys, region) do
      {:ok, _account} -> :ready
      {:error, code} -> retry(keys, region, delays, code)
    end
  end

  defp retry(keys, region, [delay | rest], code) when code in @lag_errors do
    Process.sleep(delay)
    await(keys, region, rest)
  end

  # An answer that is not the lag of a new key (a malformed one, an AWS error
  # code): SES knows the key.
  defp retry(_keys, _region, _delays, code) when code in @lag_errors, do: :not_ready
  defp retry(_keys, _region, _delays, _code), do: :ready

  # --- the steps ----------------------------------------------------------------

  defp run(admin, region, user_name, opts) do
    with {:ok, admin_user} <- caller(admin),
         {:ok, created?} <- ensure_user(admin, user_name),
         :ok <- put_policy(admin, user_name, region, created?, opts),
         :ok <- check_key_count(admin, user_name),
         {:ok, key} <- create_key(admin, user_name) do
      {:ok, %{key: key, user_name: user_name, user_created?: created?, admin_user: admin_user}}
    end
  end

  # The caller's IAM user name: `arn:aws:iam::123456789012:user/path/name`. Another
  # kind of caller (a role session) has none.
  defp caller(admin) do
    operation = sts(:get_caller_identity)

    with {:ok, body} <- call(admin, operation, @read_retries, "sts:GetCallerIdentity"),
         {:ok, arn} <- tag(body, "Arn") do
      if String.ends_with?(arn, ":root"), do: {:error, :root_key}, else: {:ok, user_in(arn)}
    end
  end

  defp user_in(arn) do
    case Regex.run(~r{:user/(?:[^/]+/)*([^/]+)\z}, arn) do
      [_, name] -> name
      _ -> nil
    end
  end

  defp ensure_user(admin, user_name) do
    case call(admin, iam(:get_user, %{"UserName" => user_name}), @read_retries, "iam:GetUser") do
      {:ok, _body} -> check_ours(admin, user_name)
      {:error, {:aws_error, "NoSuchEntity"}} -> create_user(admin, user_name)
      {:error, _code} = error -> error
    end
  end

  defp check_ours(admin, user_name) do
    operation = iam(:list_user_tags, %{"UserName" => user_name})

    with {:ok, body} <- call(admin, operation, @read_retries, "iam:ListUserTags") do
      if made_by_us?(body), do: {:ok, false}, else: {:error, :foreign_user}
    end
  end

  defp made_by_us?(body) do
    ~r{<member>(.*?)</member>}s
    |> Regex.scan(body, capture: :all_but_first)
    |> Enum.any?(fn [member] ->
      tag(member, "Key") == {:ok, @tag_key} and tag(member, "Value") == {:ok, @tag_value}
    end)
  end

  defp create_user(admin, user_name) do
    operation =
      iam(:create_user, %{
        "UserName" => user_name,
        "Tags.member.1.Key" => @tag_key,
        "Tags.member.1.Value" => @tag_value
      })

    with {:ok, _body} <- call(admin, operation, @one_attempt, "iam:CreateUser"), do: {:ok, true}
  end

  defp put_policy(admin, user_name, region, created?, opts) do
    document = IamPolicy.json(IamPolicy.setup(region: region, names: Keyword.get(opts, :names)))

    operation =
      iam(:put_user_policy, %{
        "UserName" => user_name,
        "PolicyName" => SetupScript.policy_name(:system),
        "PolicyDocument" => document
      })

    tries = if created?, do: @policy_retries, else: 0
    delay = Keyword.get(opts, :policy_retry_delay, @policy_retry_delay)

    put_user_policy(admin, operation, tries, delay)
  end

  defp put_user_policy(admin, operation, tries, delay) do
    case call(admin, operation, @read_retries, "iam:PutUserPolicy") do
      {:ok, _body} ->
        :ok

      {:error, {:aws_error, "NoSuchEntity"}} when tries > 0 ->
        Process.sleep(delay)
        put_user_policy(admin, operation, tries - 1, delay)

      {:error, _code} = error ->
        error
    end
  end

  defp check_key_count(admin, user_name) do
    operation = iam(:list_access_keys, %{"UserName" => user_name})

    with {:ok, body} <- call(admin, operation, @read_retries, "iam:ListAccessKeys") do
      if length(Regex.scan(~r{<AccessKeyId>}, body)) >= 2, do: {:error, :two_keys}, else: :ok
    end
  end

  # One attempt: see the moduledoc.
  defp create_key(admin, user_name) do
    operation = iam(:create_access_key, %{"UserName" => user_name})

    with {:ok, body} <- call(admin, operation, @one_attempt, "iam:CreateAccessKey"),
         {:ok, id} <- tag(body, "AccessKeyId"),
         {:ok, secret} <- tag(body, "SecretAccessKey") do
      {:ok, %IssuedKey{access_key_id: id, secret_access_key: secret}}
    end
  end

  # --- requests ------------------------------------------------------------------

  defp iam(action, params) do
    query(:iam, action, Map.put(params, "Version", @iam_version))
  end

  defp sts(action), do: query(:sts, action, %{"Version" => @sts_version})

  defp query(service, action, params) do
    %ExAws.Operation.Query{
      action: action,
      path: "/",
      params: Map.put(params, "Action", Macro.camelize(Atom.to_string(action))),
      service: service,
      parser: fn response, _action -> response end
    }
  end

  # The body of a good answer, or a fixed code. Nothing of a failure is kept but
  # the code (see the moduledoc).
  defp call(admin, operation, retries, action) do
    opts =
      AdminCredentials.to_opts(admin) ++
        [
          region: "us-east-1",
          retries: retries,
          http_opts: [delegate: delegate(operation.service)] ++ @http_opts,
          http_client: SanitizingHttpClient,
          telemetry_event: @telemetry_event,
          debug_requests: false
        ]

    case Request.request(operation, opts) do
      {:ok, %{body: body}} when is_binary(body) -> {:ok, body}
      {:ok, _other} -> {:error, {:aws_error, "UnexpectedResponse"}}
      {:error, reason} -> {:error, error(reason, action)}
    end
  end

  # The client ExAws would use for the service (its own `http_client`, else the
  # common one), which the sanitizing client hands the request to. Read from the
  # application environment, not through `ExAws.Config`: that resolves the region
  # too, and raises for a region ExAws does not list.
  defp delegate(service) do
    service_client(Application.get_env(:ex_aws, service)) ||
      Application.get_env(:ex_aws, :http_client)
  end

  defp service_client(settings) when is_list(settings) or is_map(settings),
    do: settings |> Map.new() |> Map.get(:http_client)

  defp service_client(_settings), do: nil

  defp error({:http_error, status, _response}, _action) when is_integer(status) and status >= 500,
    do: {:aws_error, "ServerError"}

  defp error({:http_error, status, %{body: body}}, action)
       when is_integer(status) and is_binary(body) do
    case code(body) do
      {:ok, code} -> classify(code, action)
      :error -> {:aws_error, "HttpError"}
    end
  end

  defp error({:http_error, _status, _other}, _action), do: {:aws_error, "HttpError"}
  defp error(_transport_error, _action), do: :unreachable

  defp classify(code, _action) when code in @invalid_key_codes, do: :invalid_admin_key
  defp classify(code, action) when code in @denied_codes, do: {:access_denied, action}
  defp classify(code, _action), do: {:aws_error, code}

  defp code(body) do
    case Regex.run(~r|<Code>([A-Za-z0-9_.-]{1,64})</Code>|, body) do
      [_, code] -> {:ok, code}
      _ -> :error
    end
  end

  defp tag(body, tag) do
    case Regex.run(~r{<#{tag}>([^<]+)</#{tag}>}, body) do
      [_, value] -> {:ok, String.trim(value)}
      _ -> {:error, {:aws_error, "UnexpectedResponse"}}
    end
  end
end
