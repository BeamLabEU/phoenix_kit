defmodule PhoenixKit.AWS.Request do
  @moduledoc """
  ExAws configs and requests for SES, SQS, SNS, STS and IAM, in every region.

  `ExAws.Config.new/2` looks the endpoint host up from the region in its own
  table **before** the caller's `:host` is applied, and raises "<service> not
  supported in region <region> for partition aws" for a region missing from the
  table: SES for `eu-central-2` and `ap-southeast-5`, SNS for `eu-central-2`, SQS
  and STS for `ap-southeast-5` (ExAws 2.8). For `il-central-1` and
  `mx-central-1` it does not raise but yields no host at all. An explicit `:host`
  therefore never helped. Same trap, same remedy as
  `PhoenixKit.Modules.Storage.Providers.S3Request`.

  `config/2` returns ExAws's own config whenever ExAws can resolve the region
  (that keeps what it knows, such as the `.amazonaws.com.cn` suffix of China).
  Only when it cannot, the config is built for a region ExAws knows and the real
  region is put back: it is the region requests are signed for. The host is then
  `<service>.<region>.amazonaws.com` (`email` for SES). A string host named by
  the caller, or by `config :ex_aws, <service>`, is kept instead (a `host` in the
  common `config :ex_aws` is not read). A tuple host (`{"$region", "sqs.$region.example"}`)
  is filled in with the real region, and a map host is read at the real region;
  a map with no entry for it raises `ArgumentError`.

  The region is read as ExAws reads it: the options, then
  `config :ex_aws, <service>`, then `config :ex_aws`, then `us-east-1`.

  A host is never built from a region that fails `PhoenixKit.AWS.Region.valid?/1`.
  `config/2` and `request/2` raise `ArgumentError`, naming the region only, when
  they would have to. This differs from before: ExAws raised a `RuntimeError` for
  an AWS-shaped region it lacks, and for any other shape it yielded no host, so
  the request failed with an error tuple. Callers that take the region from a
  person check it first and give their own message.

  IAM has one endpoint per partition, whatever region of it is configured:
  `iam.amazonaws.com` signed for `us-east-1`, `iam.us-gov.amazonaws.com` signed
  for `us-gov-west-1` in GovCloud, `iam.cn-north-1.amazonaws.com.cn` signed for
  `cn-north-1` in China. The partition is read from the region (the options,
  then the app's). A string host named by the caller or by `config :ex_aws,
  :iam` is kept; another kind of host raises `ArgumentError`.

  Credentials (`:access_key_id`, `:secret_access_key`, `:security_token`) are set
  only when given (`nil` counts as not given; a blank string is passed on as it
  is and AWS refuses it). Without them nothing is set and ExAws resolves them as
  it always does (environment, instance role). A key pair given here is the one
  the request is signed with: a session token from `config :ex_aws` is not sent
  with it, and an instance role named there does not replace it.
  """

  alias ExAws.Config.Defaults
  alias PhoenixKit.AWS.Region

  # Any region ExAws resolves for every service here; only used to build the
  # defaults the real region then replaces.
  @neutral_region "us-east-1"

  @credential_keys [:access_key_id, :secret_access_key, :security_token]

  @type service :: :ses | :sqs | :sns | :sts | :iam

  @doc """
  The ExAws config for `service` and `opts` (see the moduledoc). `opts` are
  ExAws's own options (`:region`, `:host`, `:retries`, `:http_opts`, ...).

  Raises `ArgumentError` when it would have to build a host from a region that is
  not shaped like an AWS region.
  """
  @spec config(service(), keyword()) :: map()
  def config(:iam, opts) do
    opts = without_nil_credentials(opts)
    {host, signing_region} = iam_endpoint(configured_region(:iam, opts))

    :iam
    |> ExAws.Config.new(Keyword.put(opts, :region, @neutral_region))
    |> Map.put(:region, signing_region)
    |> Map.put(:host, iam_host(opts) || host)
    |> with_caller_keys(opts)
  end

  def config(service, opts) when service in [:ses, :sqs, :sns, :sts] do
    opts = without_nil_credentials(opts)
    region = configured_region(service, opts)

    config =
      if ex_aws_host(service, region) do
        ExAws.Config.new(service, opts)
      else
        with_region(service, host_opts(service, region, opts), region)
      end

    with_caller_keys(config, opts)
  end

  # Not a FunctionClauseError: its message would carry `opts`, credentials included.
  def config(service, _opts) do
    raise ArgumentError, "unsupported AWS service #{inspect(service)}"
  end

  @doc """
  `ExAws.Operation.perform/2` with the config from `config/2`, for the service
  the operation belongs to, so the two cannot disagree.

  Raises `ArgumentError`, naming the service only, when it is not one of ours.
  """
  @spec request(ExAws.Operation.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def request(operation, opts \\ []) do
    ExAws.Operation.perform(operation, config(Map.get(operation, :service), opts))
  end

  @doc """
  The region ExAws would use for `service` and `opts`: the options, then
  `config :ex_aws, <service>`, then `config :ex_aws`, then `us-east-1`.
  """
  @spec configured_region(atom(), keyword()) :: String.t()
  def configured_region(service, opts) do
    settings = Map.new(Application.get_env(:ex_aws, service, []))

    configured =
      Keyword.get(opts, :region) || settings[:region] || Application.get_env(:ex_aws, :region)

    ExAws.Config.retrieve_runtime_value(configured, %{}) || @neutral_region
  end

  @doc """
  The config ExAws builds for `service` and `opts`, signed for `region`.

  It is built for a region ExAws knows, so it cannot raise on `region`, and
  `region` is put back afterwards. `opts` should name the host.
  """
  @spec with_region(atom(), keyword(), String.t()) :: map()
  def with_region(service, opts, region) do
    service
    |> ExAws.Config.new(Keyword.put(opts, :region, @neutral_region))
    |> Map.put(:region, region)
  end

  # The host ExAws resolves, or nil when its table lacks the region. This leans
  # on `ExAws.Config.Defaults.host/2`, which is not documented API: checked on
  # ExAws 2.8.3, it raises a RuntimeError for an AWS-shaped region its table lacks
  # and returns nil for any other shape. The tests that pin those gaps
  # (request_test.exs, "the bug this module exists for") fail when ExAws closes
  # them: delete or adjust them then, and this clause with them.
  defp ex_aws_host(service, region) do
    Defaults.host(service, region)
  rescue
    RuntimeError -> nil
  end

  # A string host named by the caller or by `config :ex_aws, <service>` is kept.
  # ExAws would resolve a tuple or a map host by the region the config is built
  # for, and that is the neutral one, not the real one: a region template would
  # name us-east-1's endpoint, signed for another region. So both are resolved
  # here, with the real region.
  defp host_opts(service, region, opts) do
    case Keyword.get(opts, :host) || Application.get_env(:ex_aws, service, [])[:host] do
      nil ->
        Keyword.put(opts, :host, default_host(service, region))

      {stub, template} when is_binary(stub) and is_binary(template) ->
        Keyword.put(opts, :host, String.replace(template, stub, checked_region!(region)))

      %{} = hosts ->
        case Map.get(hosts, region) do
          host when is_binary(host) ->
            Keyword.put(opts, :host, host)

          _missing ->
            raise ArgumentError, "the map host of #{service} has no entry for the region"
        end

      _host ->
        opts
    end
  end

  defp default_host(service, region),
    do: "#{host_prefix(service)}.#{checked_region!(region)}#{dns_suffix(region)}"

  defp checked_region!(region) do
    if Region.valid?(region),
      do: region,
      else: raise(ArgumentError, "#{inspect(region)} is not an AWS region")
  end

  # IAM's endpoint and the region its requests are signed for, by partition.
  defp iam_endpoint("cn-" <> _), do: {"iam.cn-north-1.amazonaws.com.cn", "cn-north-1"}
  defp iam_endpoint("us-gov-" <> _), do: {"iam.us-gov.amazonaws.com", "us-gov-west-1"}
  defp iam_endpoint(_region), do: {"iam.amazonaws.com", @neutral_region}

  defp iam_host(opts) do
    case Keyword.get(opts, :host) || Application.get_env(:ex_aws, :iam, [])[:host] do
      nil -> nil
      host when is_binary(host) -> host
      _other -> raise ArgumentError, "only a string host is supported for iam"
    end
  end

  defp host_prefix(:ses), do: "email"
  defp host_prefix(service), do: Atom.to_string(service)

  # China has its own DNS suffix; the global one does not resolve there.
  defp dns_suffix("cn-" <> _), do: ".amazonaws.com.cn"
  defp dns_suffix(_region), do: ".amazonaws.com"

  # A key pair given here is a long-lived IAM user's: a session token from
  # `config :ex_aws` belongs to another identity, and ExAws would send it along
  # (AWS then refuses the request). The key is removed rather than set to nil:
  # ExAws adds the token header whenever the key is present.
  #
  # The pair itself is put back too. With `security_token: [..., :instance_role]`
  # in `config :ex_aws` (what ExAws's README prescribes for a host with an
  # instance role) ExAws resolves that entry to the role's key id, secret and
  # token and merges all three over the caller's pair: without this the request
  # would be signed with the role's temporary pair and no token.
  defp with_caller_keys(config, opts) do
    case {opts[:access_key_id], opts[:secret_access_key], opts[:security_token]} do
      {id, secret, nil} when is_binary(id) and is_binary(secret) ->
        config
        |> Map.delete(:security_token)
        |> Map.merge(%{access_key_id: id, secret_access_key: secret})

      _pair_with_a_token_or_no_pair ->
        config
    end
  end

  # An unset credential would override ExAws's own resolution with nil. A blank
  # one is not unset: falling back to ambient credentials for it would sign a
  # request with a key the caller never named.
  defp without_nil_credentials(opts) do
    Enum.reject(opts, fn {key, value} -> key in @credential_keys and is_nil(value) end)
  end
end
