defmodule PhoenixKit.AWS.SESRegions do
  @moduledoc """
  The AWS regions that have an Amazon SES API endpoint.

  Source: the "Amazon Simple Email Service endpoints" table of
  https://docs.aws.amazon.com/general/latest/gr/ses.html, read 2026-12-04.
  GovCloud regions are left out: they are a separate partition with its own
  account type.

  The names are AWS's proper names for the regions, shown as they are, not
  translated.

  ## Regions the list lacks

  The list is as old as this release. A host that sends from a region AWS opened
  later, or from GovCloud, names it in its config and it is offered, checked and
  accepted like the others:

      config :phoenix_kit, :ses_extra_regions, [
        {"us-gov-west-1", "AWS GovCloud (US-West)"},
        "eu-north-2"
      ]

  An entry is `{code, name}` or a bare code. It is read at runtime, so
  `runtime.exs` works. An entry whose code fails `PhoenixKit.AWS.Region.valid?/1`
  is ignored: a region goes into a hostname.

  Being in the list says a connection may be saved and checked there. It does not
  say the region is in the commercial partition: what depends on that asks
  `PhoenixKit.AWS.Region.partition/1` or `commercial?/1` (the ARNs of the
  policies, the temporary admin key, which is refused outside it).
  """

  alias PhoenixKit.AWS.Region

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

  @doc """
  The regions as `{code, name}`: the United States first, then by code, then the
  host's own (`config :phoenix_kit, :ses_extra_regions`, see the moduledoc).
  """
  @spec list() :: [{String.t(), String.t()}]
  def list, do: @regions ++ extra()

  @doc "The region codes."
  @spec codes() :: [String.t()]
  def codes, do: Enum.map(list(), &elem(&1, 0))

  @doc "The name of a region, or `nil` when it is not in the list."
  @spec name(term()) :: String.t() | nil
  def name(code) do
    case Map.fetch(@names, code) do
      {:ok, name} -> name
      :error -> extra() |> List.keyfind(code, 0, {code, nil}) |> elem(1)
    end
  end

  @doc "Whether `code` is a region in the list."
  @spec known?(term()) :: boolean()
  def known?(code), do: Map.has_key?(@names, code) or List.keymember?(extra(), code, 0)

  defp extra do
    :phoenix_kit
    |> Application.get_env(:ses_extra_regions, [])
    |> List.wrap()
    |> Enum.flat_map(&extra_entry/1)
    |> Enum.reject(fn {code, _name} -> Map.has_key?(@names, code) end)
    |> Enum.uniq_by(&elem(&1, 0))
  end

  defp extra_entry({code, name}) when is_binary(code) and is_binary(name),
    do: if(Region.valid?(code), do: [{code, name}], else: [])

  defp extra_entry(code) when is_binary(code), do: extra_entry({code, code})
  defp extra_entry(_other), do: []
end
