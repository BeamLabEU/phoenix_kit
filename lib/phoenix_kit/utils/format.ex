defmodule PhoenixKit.Utils.Format do
  @moduledoc """
  Workspace-shared formatting helpers for numeric / size values.
  """

  @doc """
  Formats a byte count as a human-readable size string.

  Accepts an integer, `Decimal`, or `nil`. Returns the `:unknown` option
  string for `nil` (or any unrecognised input) and rounds to `:decimals`
  decimal places for the chosen unit. The unit auto-scales to B / KB /
  MB / GB based on the size.

  ## Options

  - `:decimals` — decimal places for KB/MB/GB output. Default `1`.
  - `:unknown` — string returned for `nil` or unrecognised inputs.
    Default `"Unknown"`. Pass `"0 B"` to mimic the file-picker shape.
  - `:base` — `1024` (binary, default) or `1000` (decimal/SI). Some
    media-browser surfaces use the decimal convention to match what
    operating systems show; everything else defaults to the binary
    convention common in dev tooling.

  ## Examples

      iex> PhoenixKit.Utils.Format.bytes(0)
      "0 B"

      iex> PhoenixKit.Utils.Format.bytes(1500)
      "1.5 KB"

      iex> PhoenixKit.Utils.Format.bytes(1_500_000, decimals: 2)
      "1.43 MB"

      iex> PhoenixKit.Utils.Format.bytes(1_500_000, base: 1000, decimals: 2)
      "1.5 MB"

      iex> PhoenixKit.Utils.Format.bytes(nil, unknown: "0 B")
      "0 B"

      iex> PhoenixKit.Utils.Format.bytes(1_023_949)
      "1.0 MB"
  """
  @spec bytes(integer() | Decimal.t() | nil, keyword()) :: String.t()
  def bytes(value, opts \\ [])

  def bytes(nil, opts), do: Keyword.get(opts, :unknown, "Unknown")
  def bytes(0, _opts), do: "0 B"

  def bytes(%Decimal{} = d, opts) do
    d |> Decimal.to_integer() |> bytes(opts)
  end

  def bytes(n, opts) when is_number(n) and n > 0 do
    decimals = Keyword.get(opts, :decimals, 1)
    {kb, mb, gb} = unit_thresholds(Keyword.get(opts, :base, 1024))

    cond do
      n >= gb -> sized(n / gb, decimals, "GB")
      n >= mb -> sized(n, mb, gb, decimals, "MB", "GB")
      n >= kb -> sized(n, kb, mb, decimals, "KB", "MB")
      true -> "#{n} B"
    end
  end

  def bytes(_, opts), do: Keyword.get(opts, :unknown, "Unknown")

  @doc """
  The heroicon name for a stored file, by its Storage `file_type` (and PDF
  by MIME type) — what every module's file list shows beside a name.

      iex> PhoenixKit.Utils.Format.file_icon(%{file_type: "image"})
      "hero-photo"

      iex> PhoenixKit.Utils.Format.file_icon(%{file_type: "document", mime_type: "application/pdf"})
      "hero-document-text"

      iex> PhoenixKit.Utils.Format.file_icon(nil)
      "hero-document"
  """
  @spec file_icon(map() | nil) :: String.t()
  def file_icon(%{file_type: "image"}), do: "hero-photo"
  def file_icon(%{file_type: "video"}), do: "hero-film"
  def file_icon(%{file_type: "audio"}), do: "hero-musical-note"
  def file_icon(%{file_type: "archive"}), do: "hero-archive-box"
  def file_icon(%{mime_type: "application/pdf"}), do: "hero-document-text"
  def file_icon(_), do: "hero-document"

  defp unit_thresholds(1000), do: {1_000, 1_000_000, 1_000_000_000}
  defp unit_thresholds(_), do: {1024, 1_048_576, 1_073_741_824}

  # `"#{1000.0}"` is `"1.0e3"`. A unit that rounds to 1000 steps up
  # (`1_023_949` bytes is `1.0 MB`, not `1.0e3 KB`). Gigabytes stay `1000.0 GB`.
  defp sized(n, unit, next, decimals, suffix, next_suffix) do
    if is_integer(decimals) and decimals >= 0 and Float.round(n / unit, decimals) >= 1000 do
      sized(n / next, decimals, next_suffix)
    else
      sized(n / unit, decimals, suffix)
    end
  end

  defp sized(value, decimals, suffix) do
    rounded = if is_integer(decimals), do: Float.round(value, decimals), else: value
    coefficient(rounded, decimals) <> " " <> suffix
  end

  # Fixed decimals, then the trailing zeros `"#{float}"` used to drop, so
  # `1.50` stays `1.5`. A whole number keeps one place (`1.0`), and `1000.0`
  # stays `1000.0` rather than `1.0e3`.
  defp coefficient(rounded, decimals) when is_integer(decimals) and decimals >= 0 do
    case rounded |> :erlang.float_to_binary(decimals: decimals) |> String.split(".", parts: 2) do
      [whole, fraction] ->
        fraction = String.trim_trailing(fraction, "0")
        fraction = if fraction == "", do: "0", else: fraction
        whole <> "." <> fraction

      [whole] ->
        whole
    end
  end

  defp coefficient(rounded, _decimals), do: to_string(rounded)
end
