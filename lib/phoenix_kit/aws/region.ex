defmodule PhoenixKit.AWS.Region do
  @moduledoc """
  The shape of an AWS region code, checked before one goes into a hostname.
  """

  @doc """
  Whether `region` is shaped like an AWS region: a 2-4 letter prefix
  (`us-east-1` ... `eusc-de-east-1`) and a small number. It does not say the
  region exists.

  The pattern ends in `\\z`, not `$`: the latter also matches before a trailing
  newline, which would end up in a hostname.
  """
  @spec valid?(term()) :: boolean()
  def valid?(region) when is_binary(region) do
    Regex.match?(~r/^[a-z]{2,4}(-[a-z]+)+-\d{1,2}\z/, region)
  end

  def valid?(_region), do: false

  @doc """
  The AWS partition `region` is in, as an ARN spells it. Anything that is not
  shaped like a region of another partition is `"aws"`, the placeholder a policy
  shows before a region is chosen included.

      iex> PhoenixKit.AWS.Region.partition("eu-north-1")
      "aws"
      iex> PhoenixKit.AWS.Region.partition("us-gov-west-1")
      "aws-us-gov"
      iex> PhoenixKit.AWS.Region.partition("cn-north-1")
      "aws-cn"
      iex> PhoenixKit.AWS.Region.partition("eusc-de-east-1")
      "aws-eusc"
  """
  @spec partition(term()) :: String.t()
  def partition("us-gov-" <> _rest), do: "aws-us-gov"
  def partition("cn-" <> _rest), do: "aws-cn"
  def partition("eusc-" <> _rest), do: "aws-eusc"
  def partition("us-isob-" <> _rest), do: "aws-iso-b"
  def partition("us-isof-" <> _rest), do: "aws-iso-f"
  def partition("eu-isoe-" <> _rest), do: "aws-iso-e"
  def partition("us-iso-" <> _rest), do: "aws-iso"
  def partition(_region), do: "aws"

  @doc """
  The DNS suffix of the partition `region` is in: a regional endpoint is
  `<service>.<region>.<suffix>`. Derived from `partition/1`, so a region of a
  partition this module knows never gets the commercial suffix, whose name does
  not resolve there at all. Anything that is not shaped like a region of
  another partition gets the commercial one, as `partition/1` does.

      iex> PhoenixKit.AWS.Region.dns_suffix("eu-north-1")
      "amazonaws.com"
      iex> PhoenixKit.AWS.Region.dns_suffix("us-gov-west-1")
      "amazonaws.com"
      iex> PhoenixKit.AWS.Region.dns_suffix("cn-north-1")
      "amazonaws.com.cn"
      iex> PhoenixKit.AWS.Region.dns_suffix("eusc-de-east-1")
      "amazonaws.eu"
      iex> PhoenixKit.AWS.Region.dns_suffix("us-iso-east-1")
      "c2s.ic.gov"
      iex> PhoenixKit.AWS.Region.dns_suffix("us-isob-east-1")
      "sc2s.sgov.gov"
      iex> PhoenixKit.AWS.Region.dns_suffix("us-isof-east-1")
      "csp.hci.ic.gov"
      iex> PhoenixKit.AWS.Region.dns_suffix("eu-isoe-west-1")
      "cloud.adc-e.uk"
  """
  @spec dns_suffix(term()) :: String.t()
  def dns_suffix(region) do
    case partition(region) do
      "aws-cn" -> "amazonaws.com.cn"
      "aws-eusc" -> "amazonaws.eu"
      "aws-iso" -> "c2s.ic.gov"
      "aws-iso-b" -> "sc2s.sgov.gov"
      "aws-iso-f" -> "csp.hci.ic.gov"
      "aws-iso-e" -> "cloud.adc-e.uk"
      _partition -> "amazonaws.com"
    end
  end

  @doc """
  Whether `region` is a valid region of the commercial partition. The tools that
  ask the commercial IAM and STS (`PhoenixKit.AWS.IamProvisioner`) work there
  only: a key of GovCloud or China is another account in another partition.
  """
  @spec commercial?(term()) :: boolean()
  def commercial?(region), do: valid?(region) and partition(region) == "aws"

  @default_console_host "console.aws.amazon.com"

  @doc """
  The host of the AWS console for `region`: the regional one for a valid region,
  the global one otherwise (a link must never carry a made-up host).

      iex> PhoenixKit.AWS.Region.console_host("eu-north-1")
      "eu-north-1.console.aws.amazon.com"
      iex> PhoenixKit.AWS.Region.console_host("x.evil.com/")
      "console.aws.amazon.com"
  """
  @spec console_host(term()) :: String.t()
  def console_host(region) do
    if valid?(region), do: "#{region}.#{@default_console_host}", else: @default_console_host
  end

  @doc """
  The query string that opens a console page in `region`: `?region=<region>` for
  a valid region, empty otherwise.

      iex> PhoenixKit.AWS.Region.region_query("eu-north-1")
      "?region=eu-north-1"
      iex> PhoenixKit.AWS.Region.region_query("")
      ""
  """
  @spec region_query(term()) :: String.t()
  def region_query(region), do: if(valid?(region), do: "?region=#{region}", else: "")
end
