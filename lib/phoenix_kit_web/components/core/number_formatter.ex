defmodule PhoenixKitWeb.Components.Core.NumberFormatter do
  @moduledoc """
  Number formatting components for PhoenixKit.

  Provides components for displaying numbers with proper formatting including
  thousand separators, abbreviations, and custom formatting options.
  """

  use Phoenix.Component

  alias PhoenixKit.Utils.Number

  @doc """
  Displays a formatted number with thousand separators.

  ## Attributes
  - `number` - The number to format (required, integer or float)
  - `format` - Format style (default: :grouped)
    - `:grouped` - Add comma separators (1,234,567)
    - `:short` - Abbreviate large numbers (1.2M, 3.5K)
  - `decimals` - Decimal places to keep. Required to format a float at all —
    see below.
  - `locale` - Write the number the way this language does (`"et"`, `"de"`, or
    `:current` for the page's language): `1 234 567` and `2,5` in Estonian,
    `1.234.567` in German. Default `nil` keeps the output below. See
    `PhoenixKit.Utils.Number.format/2`.
  - `class` - Additional CSS classes

  ## Floats

  Both formats used to guard on `is_integer/1`, so a float fell through to
  `to_string/1` and `1234.5` rendered as `"1234.5"` — ungrouped, in a component
  whose entire job is grouping.

  Passing `decimals:` now rounds and groups the whole part:

      <.formatted_number number={1234.5} decimals={2} />   # 1,234.50

  ⚠️ Without `decimals:` a float still renders as before. Grouping floats by
  default would silently change output for every existing float caller, which is
  a behaviour change rather than a fix — so it is opt-in.

  ## Examples

      <.formatted_number number={1234567} />
      # Renders: 1,234,567

      <.formatted_number number={1234567} format={:short} />
      # Renders: 1.2M

      <.formatted_number number={1234.5} decimals={2} />
      # Renders: 1,234.50

      <.formatted_number number={0} />
      # Renders: 0

      <.formatted_number number={1234.5} decimals={2} locale={:current} />
      # Renders: 1 234,50 on an Estonian page, 1,234.50 on an English one
  """
  attr :number, :any, required: true
  attr :format, :atom, default: :grouped, values: [:grouped, :short]

  attr :decimals, :integer,
    default: nil,
    doc: "Decimal places. Opt-in for floats; omitting it preserves existing output."

  attr :locale, :any,
    default: nil,
    doc: ~s|A language code or `:current`. Opt-in; `nil` writes `1,234,567` as before.|

  attr :class, :string, default: ""

  def formatted_number(assigns) do
    formatted =
      case assigns[:locale] do
        nil -> format_number_value(assigns.number, assigns.format, assigns[:decimals])
        locale -> format_localized(assigns.number, assigns.format, assigns[:decimals], locale)
      end

    assigns = assign(assigns, :formatted, formatted)

    ~H"""
    <span class={@class}>{@formatted}</span>
    """
  end

  # Private helper functions

  # With a locale every number is grouped, floats included: the attribute is
  # new, so no existing caller's output changes. `:short` keeps its K/M/B and
  # takes the language's decimal mark.
  defp format_localized(number, :short, decimals, locale) do
    {_group, mark} = Number.separators(locale)

    cond do
      keep_fraction?(number, decimals) ->
        # Below the first abbreviation the unlocalized path writes the number as
        # it is — fraction included. Truncating here (short_input/2) rendered
        # 4.7 as "4" and 999.95 as "999".
        Number.format(number, locale: locale)

      fixed_short?(number, decimals) ->
        # `decimals:` is places to keep. Below 1,000 that is the number itself
        # (`4.7` with `decimals: 1` was `4`). At 1,000 or more it only decides
        # which suffix, as the unlocalized path does.
        Number.format(number, locale: locale, decimals: decimals)

      true ->
        number
        |> short_input(decimals)
        |> format_number_value(:short)
        |> String.replace(".", mark)
    end
  end

  defp format_localized(number, _format, decimals, locale) when is_number(number) do
    Number.format(number, locale: locale, decimals: decimals)
  end

  defp format_localized(%Decimal{} = number, _format, decimals, locale) do
    Number.format(number, locale: locale, decimals: decimals)
  end

  defp format_localized(number, _format, _decimals, _locale), do: to_string(number)

  # `keep_fraction?/2` says when the truncating path below must not happen:
  # without `decimals:` and below the first abbreviation, the unlocalized path
  # writes the number as it is. Everything else truncates first, as it does
  # today — an explicit `decimals:` rounds then truncates (the unlocalized
  # path does too), a value of 1000 or more abbreviates, and a NaN or infinite
  # Decimal is written as before rather than through Number.format/2.
  defp keep_fraction?(number, nil) when is_float(number), do: number < 1_000

  defp keep_fraction?(%Decimal{} = number, nil) do
    not (Decimal.nan?(number) or Decimal.inf?(number)) and
      Decimal.compare(number, Decimal.new(1000)) == :lt
  end

  defp keep_fraction?(_number, _decimals), do: false

  defp fixed_short?(number, decimals)
       when is_float(number) and is_integer(decimals) and decimals >= 0 do
    abs(Float.round(number, decimals)) < 1_000
  end

  defp fixed_short?(%Decimal{} = number, decimals)
       when is_integer(decimals) and decimals >= 0 do
    rounded = Decimal.round(number, decimals)

    not (Decimal.nan?(rounded) or Decimal.inf?(rounded)) and
      Decimal.compare(Decimal.abs(rounded), Decimal.new(1000)) == :lt
  end

  defp fixed_short?(_number, _decimals), do: false

  # As the unlocalized path: a float or Decimal is rounded to `decimals` first.
  defp short_input(number, decimals) when is_float(number) and is_integer(decimals),
    do: trunc(Float.round(number, decimals))

  defp short_input(number, _decimals) when is_float(number), do: trunc(number)

  defp short_input(%Decimal{} = number, decimals) do
    if Decimal.nan?(number) or Decimal.inf?(number) do
      number
    else
      rounded =
        if is_integer(decimals) and decimals >= 0,
          do: Decimal.round(number, decimals),
          else: number

      rounded |> Decimal.round(0, :down) |> Decimal.to_integer()
    end
  end

  defp short_input(number, _decimals), do: number

  # A float with an explicit precision: round, then group the whole part and
  # reattach the fraction. Guarded on `decimals` so an existing float caller,
  # which passes none, keeps the output it has today.
  defp format_number_value(number, format, decimals)
       when is_float(number) and is_integer(decimals) do
    rounded = Float.round(number, decimals)

    case format do
      :short ->
        # `Float.round/2` above has already refused a negative `decimals`.
        if abs(rounded) < 1_000 do
          :erlang.float_to_binary(rounded, decimals: decimals)
        else
          format_number_value(trunc(rounded), :short, nil)
        end

      _ ->
        # `decimals: 0` renders no decimal point at all.
        case rounded
             |> :erlang.float_to_binary(decimals: decimals)
             |> String.split(".", parts: 2) do
          [whole, fraction] -> group_digits(whole) <> "." <> fraction
          [whole] -> group_digits(whole)
        end
    end
  end

  defp format_number_value(number, format, _decimals),
    do: format_number_value(number, format)

  # Format number with thousand separators
  defp format_number_value(number, :grouped) when is_integer(number) do
    group_digits(to_string(number))
  end

  # Format number with abbreviations (K, M, B)
  defp format_number_value(number, :short) when is_integer(number) do
    Number.format_short(number)
  end

  # Fallback for non-integers
  defp format_number_value(number, _format), do: to_string(number)

  # Comma-groups a digit string, preserving a leading minus sign — grouping
  # "-1234" from the right would otherwise produce "-,123,4".
  defp group_digits("-" <> digits), do: "-" <> group_digits(digits)

  defp group_digits(digits) do
    digits
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.chunk_every(3)
    |> Enum.map(&Enum.reverse/1)
    |> Enum.reverse()
    |> Enum.map_join(",", &Enum.join/1)
  end
end
