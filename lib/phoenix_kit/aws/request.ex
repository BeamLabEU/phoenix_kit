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
  common `config :ex_aws` is not read). A tuple host in `config :ex_aws,
  <service>` is resolved by ExAws against the neutral region, as `S3Request`
  always did. A map host is not supported for such a region: `config/2` raises
  `ArgumentError`.

  The region is read as ExAws reads it: the options, then
  `config :ex_aws, <service>`, then `config :ex_aws`, then `us-east-1`.

  A host is never built from a region that fails `PhoenixKit.AWS.Region.valid?/1`.
  `config/2` and `request/2` raise `ArgumentError`, naming the region only, when
  they would have to. This differs from before: ExAws raised a `RuntimeError` for
  an AWS-shaped region it lacks, and for any other shape it yielded no host, so
  the request failed with an error tuple. Callers that take the region from a
  person check it first and give their own message.

  IAM is global: its host is `iam.amazonaws.com` (unless `:host` is given) and
  requests are signed for `us-east-1`, whatever region the app configures.

  Credentials (`:access_key_id`, `:secret_access_key`, `:security_token`) are set
  only when given (`nil` counts as not given; a blank string is passed on as it
  is and AWS refuses it). Without them nothing is set and ExAws resolves them as
  it always does (environment, instance role). A session token from
  `config :ex_aws` is not sent with explicit keys that come without one.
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

    :iam
    |> ExAws.Config.new(Keyword.put(opts, :region, @neutral_region))
    |> Map.put(:host, Keyword.get(opts, :host) || "iam.amazonaws.com")
    |> without_app_token(opts)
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

    without_app_token(config, opts)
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

  # A host named by the caller or by `config :ex_aws, <service>` is kept; a tuple
  # one is left to ExAws (see the moduledoc). ExAws resolves a map host by the
  # region, and the neutral one is not the real one.
  defp host_opts(service, region, opts) do
    case Keyword.get(opts, :host) || Application.get_env(:ex_aws, service, [])[:host] do
      nil -> Keyword.put(opts, :host, default_host(service, region))
      host when is_map(host) -> raise ArgumentError, "a map host is not supported for #{service}"
      _host -> opts
    end
  end

  defp default_host(service, region) do
    if Region.valid?(region) do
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

  # An unset credential would override ExAws's own resolution with nil. A blank
  # one is not unset: falling back to ambient credentials for it would sign a
  # request with a key the caller never named.
  defp without_nil_credentials(opts) do
    Enum.reject(opts, fn {key, value} -> key in @credential_keys and is_nil(value) end)
  end
end
