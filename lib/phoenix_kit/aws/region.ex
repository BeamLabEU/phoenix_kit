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
