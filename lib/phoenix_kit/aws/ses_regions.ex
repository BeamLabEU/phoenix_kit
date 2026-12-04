defmodule PhoenixKit.AWS.SESRegions do
  @moduledoc """
  The AWS regions that have an Amazon SES API endpoint.

  Source: the "Amazon Simple Email Service endpoints" table of
  https://docs.aws.amazon.com/general/latest/gr/ses.html, read 2026-12-04.
  GovCloud regions are left out: they are a separate partition with its own
  account type.

  The names are AWS's proper names for the regions, shown as they are, not
  translated.
  """

  @regions [
    {"us-east-1", "US East (N. Virginia)"},
    {"us-east-2", "US East (Ohio)"},
    {"us-west-1", "US West (N. California)"},
    {"us-west-2", "US West (Oregon)"},
    {"af-south-1", "Africa (Cape Town)"},
    {"ap-east-2", "Asia Pacific (Taipei)"},
    {"ap-northeast-1", "Asia Pacific (Tokyo)"},
    {"ap-northeast-2", "Asia Pacific (Seoul)"},
    {"ap-northeast-3", "Asia Pacific (Osaka)"},
    {"ap-south-1", "Asia Pacific (Mumbai)"},
    {"ap-south-2", "Asia Pacific (Hyderabad)"},
    {"ap-southeast-1", "Asia Pacific (Singapore)"},
    {"ap-southeast-2", "Asia Pacific (Sydney)"},
    {"ap-southeast-3", "Asia Pacific (Jakarta)"},
    {"ap-southeast-4", "Asia Pacific (Melbourne)"},
    {"ap-southeast-5", "Asia Pacific (Malaysia)"},
    {"ap-southeast-6", "Asia Pacific (New Zealand)"},
    {"ap-southeast-7", "Asia Pacific (Thailand)"},
    {"ca-central-1", "Canada (Central)"},
    {"ca-west-1", "Canada West (Calgary)"},
    {"eu-central-1", "Europe (Frankfurt)"},
    {"eu-central-2", "Europe (Zurich)"},
    {"eu-north-1", "Europe (Stockholm)"},
    {"eu-south-1", "Europe (Milan)"},
    {"eu-south-2", "Europe (Spain)"},
    {"eu-west-1", "Europe (Ireland)"},
    {"eu-west-2", "Europe (London)"},
    {"eu-west-3", "Europe (Paris)"},
    {"il-central-1", "Israel (Tel Aviv)"},
    {"me-south-1", "Middle East (Bahrain)"},
    {"mx-central-1", "Mexico (Central)"},
    {"sa-east-1", "South America (São Paulo)"}
  ]

  @names Map.new(@regions)

  @doc "The regions as `{code, name}`, in AWS's documentation order."
  @spec list() :: [{String.t(), String.t()}]
  def list, do: @regions

  @doc "The region codes."
  @spec codes() :: [String.t()]
  def codes, do: Enum.map(@regions, &elem(&1, 0))

  @doc "The name of a region, or `nil` when it is not in the list."
  @spec name(term()) :: String.t() | nil
  def name(code), do: Map.get(@names, code)

  @doc "Whether `code` is a region in the list."
  @spec known?(term()) :: boolean()
  def known?(code), do: Map.has_key?(@names, code)
end
