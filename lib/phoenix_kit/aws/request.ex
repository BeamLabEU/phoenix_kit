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
  `<service>.<region>.amazonaws.com` (`email` for SES), unless the caller or
  `config :ex_aws, <service>` names one.

  The region is read as ExAws reads it: the options, then
  `config :ex_aws, <service>`, then `config :ex_aws`, then `us-east-1`. A host
  built here is never built from a region that fails
  `PhoenixKit.Integrations.Validators.valid_aws_region?/1`: `config/2` raises
  `ArgumentError` instead (as it raised for such regions before), so callers
  that take the region from a person check it first and give their own message.

  IAM is global: its host is always `iam.amazonaws.com` and requests are signed
  for `us-east-1`, whatever region the app configures.

  Credentials (`:access_key_id`, `:secret_access_key`, `:security_token`) are set
  only when given. Without them nothing is set and ExAws resolves them as it
  always does (environment, instance role).
  """

  alias ExAws.Config.Defaults
  alias PhoenixKit.Integrations.Validators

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
    opts = without_blank_credentials(opts)

    :iam
    |> ExAws.Config.new(Keyword.put(opts, :region, @neutral_region))
    |> Map.put(:host, Keyword.get(opts, :host) || "iam.amazonaws.com")
    |> without_app_token(opts)
  end

  def config(service, opts) when service in [:ses, :sqs, :sns, :sts] do
    opts = without_blank_credentials(opts)
    region = configured_region(service, opts)

    config =
      if ex_aws_host(service, region) do
        ExAws.Config.new(service, opts)
      else
        with_region(service, host_opts(service, region, opts), region)
      end

    without_app_token(config, opts)
  end

  # Not a FunctionClauseError: its message would carry `opts`, credentials included.
  def config(service, _opts) do
    raise ArgumentError, "unsupported AWS service #{inspect(service)}"
  end

  @doc "`ExAws.Operation.perform/2` with the config from `config/2`."
  @spec request(ExAws.Operation.t(), service(), keyword()) :: {:ok, term()} | {:error, term()}
  def request(operation, service, opts \\ []) do
    ExAws.Operation.perform(operation, config(service, opts))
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

  # The host ExAws resolves, or nil when its table lacks the region (it raises
  # for AWS-shaped regions it lacks and returns nil for the rest).
  defp ex_aws_host(service, region) when is_binary(region) do
    Defaults.host(service, region)
  rescue
    RuntimeError -> nil
  end

  defp ex_aws_host(_service, _region), do: nil

  # A host named by the caller or by `config :ex_aws, <service>` is kept.
  defp host_opts(service, region, opts) do
    if Keyword.get(opts, :host) || Application.get_env(:ex_aws, service, [])[:host] do
      opts
    else
      Keyword.put(opts, :host, default_host(service, region))
    end
  end

  defp default_host(service, region) do
    if Validators.valid_aws_region?(region) do
      "#{host_prefix(service)}.#{region}#{dns_suffix(region)}"
    else
      raise ArgumentError, "#{inspect(region)} is not an AWS region"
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
  defp without_app_token(config, opts) do
    if opts[:access_key_id] && opts[:secret_access_key] && is_nil(opts[:security_token]) do
      Map.delete(config, :security_token)
    else
      config
    end
  end

  # An unset credential would override ExAws's own resolution with nil.
  defp without_blank_credentials(opts) do
    Enum.reject(opts, fn {key, value} -> key in @credential_keys and value in [nil, ""] end)
  end
end
