defmodule PhoenixKit.Utils.Number do
  @moduledoc """
  Number formatting and parsing utilities for PhoenixKit.

  Formatting: thousand separators, abbreviations, percentages. Parsing:
  `parse_decimal/2` turns what a person typed into a form field ("2,5",
  "1 234.56") into a `Decimal` — pair it with
  `PhoenixKitWeb.Components.Core.DecimalInput.decimal_input/1`.
  """

  @doc """
  Formats a number with thousand separators.

  ## Examples

      iex> PhoenixKit.Utils.Number.format(1234567)
      "1,234,567"

      iex> PhoenixKit.Utils.Number.format(0)
      "0"

      iex> PhoenixKit.Utils.Number.format(nil)
      "0"
  """
  @spec format(integer() | nil) :: String.t()
  def format(number) when is_integer(number) do
    number
    |> to_string()
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.chunk_every(3)
    |> Enum.map(&Enum.reverse/1)
    |> Enum.reverse()
    |> Enum.map_join(",", &Enum.join/1)
  end

  def format(_number), do: "0"

  # Languages that group thousands with a comma and mark decimals with a
  # point; those that group with a point and mark with a comma. Every other
  # language groups with a no-break space and marks with a comma (et, ru, fr,
  # pl, uk, …), where `1,234` would read as one and a bit.
  @point_languages ~w(en ja ko zh he th hi ms fil ga)
  @dot_group_languages ~w(de es it nl pt id da tr el sl hr sr ro is vi)
  @nbsp "\u00A0"

  @doc """
  Formats a number the way a language writes it: thousands grouped, and the
  decimal mark that language uses.

  Without `:locale` the separators are `format/1`'s (`1,234,567`, a point
  for decimals), so a non-negative integer prints exactly as `format/1`
  prints it. A negative one prints right here (`-123`) where `format/1`
  writes `-,123`.

  ## Options

    * `:locale` — a language code (`"et"`, `"de-CH"`; only the base language
      counts), or `:current` for the current `PhoenixKitWeb.Gettext` locale,
      which core sets for the page. See `separators/1`.
    * `:decimals` — round to this many decimal places and always show them
      (`decimals: 2` writes `5` as `5.00`). Without it an integer has no
      fraction and a float or `Decimal` keeps the digits it has.

  Integers, floats and `Decimal`s are accepted; anything else gives `"0"`, as
  `format/1` does.

  ## Examples

      iex> PhoenixKit.Utils.Number.format(1234567, locale: "en")
      "1,234,567"

      iex> PhoenixKit.Utils.Number.format(1234567.5, locale: "de")
      "1.234.567,5"

      iex> PhoenixKit.Utils.Number.format(1048576, locale: "et")
      "1\u00A0048\u00A0576"

      iex> PhoenixKit.Utils.Number.format(Decimal.new("2.5"), locale: "ru", decimals: 2)
      "2,50"

      iex> PhoenixKit.Utils.Number.format(-1234.567, decimals: 1)
      "-1,234.6"
  """
  @spec format(number() | Decimal.t() | nil, keyword()) :: String.t()
  def format(number, opts) when is_list(opts) do
    case number_parts(number, Keyword.get(opts, :decimals)) do
      nil ->
        "0"

      {sign, whole, fraction} ->
        {group, mark} = separators(Keyword.get(opts, :locale))
        grouped = group_thousands(whole, group)
        if fraction == "", do: sign <> grouped, else: sign <> grouped <> mark <> fraction
    end
  end

  @doc """
  The thousands separator and decimal mark of a language, as
  `{group, decimal}`: `{",", "."}` for English, `{".", ","}` for German,
  `{"\\u00A0", ","}` (a no-break space) for Estonian, Russian, French and
  most others. `nil` gives English's; `:current` reads the current
  `PhoenixKitWeb.Gettext` locale.

      iex> PhoenixKit.Utils.Number.separators("pt-BR")
      {".", ","}
  """
  @spec separators(String.t() | :current | nil) :: {String.t(), String.t()}
  def separators(nil), do: {",", "."}
  def separators(""), do: separators(nil)
  def separators(:current), do: separators(Gettext.get_locale(PhoenixKitWeb.Gettext))

  def separators(locale) when is_binary(locale) do
    trimmed = String.trim(locale)

    if trimmed == "" do
      separators(nil)
    else
      language = trimmed |> String.split(["-", "_"]) |> hd() |> String.downcase()

      cond do
        language in @point_languages -> {",", "."}
        language in @dot_group_languages -> {".", ","}
        true -> {@nbsp, ","}
      end
    end
  end

  def separators(_locale), do: separators(nil)

  # Currencies written with a sign of their own; any other code is written
  # as the code ("CHF 5.00", "5,00 SEK").
  @currency_symbols %{
    "USD" => "$",
    "EUR" => "€",
    "GBP" => "£",
    "JPY" => "¥",
    "CNY" => "¥",
    "INR" => "₹",
    "RUB" => "₽",
    "UAH" => "₴",
    "PLN" => "zł"
  }

  # Currencies with no minor unit in use (ISO 4217 / CLDR zero-digit ones).
  @zero_decimal_currencies ~w(BIF CLP DJF GNF ISK JPY KMF KRW PYG RWF UGX UYI VND VUV XAF XOF XPF)

  # Currencies divided into thousandths (ISO 4217): two decimals would round
  # a real amount away.
  @three_decimal_currencies ~w(BHD IQD JOD KWD LYD OMR TND)

  # Languages that write the sign before the amount, with a space after it;
  # `@point_languages` write it before with none ("$1,234.50"); every other
  # language writes it after, with a space ("1 234,50 €").
  @prefix_space_languages ~w(nl pt)

  @doc """
  Formats an amount of money the way a language writes it: `format/2`'s
  separators, the currency's sign where that language puts it, and two
  decimals (none for `JPY`, `KRW`, `XOF` and other currencies without
  cents, three for `KWD`, `BHD`, `TND` and the other dinars and rials
  divided into thousandths).

  English and the languages `separators/1` writes with a decimal point put
  the sign first (`$1,234.50`); Dutch and Portuguese put it first with a
  space (`€ 1.234,50`); the others put it after, with a space
  (`1.234,50 €`, `1 234,50 $`). A currency without a sign in the short list
  here is written as its code (`CHF 5.00`, `5,00 CHF`). The space is a
  no-break one.

  ## Options

    * `:locale` — as `format/2`: a language code, or `:current` for the
      page's. Without it, English.
    * `:decimals` — the fewest decimals to show (default 2, or the
      currency's own 0 or 3).
    * `:max_decimals` — round to this many instead, dropping trailing zeros
      down to `:decimals` (`decimals: 2, max_decimals: 5` writes `0.00003`
      as `$0.00003` and `1.5` as `$1.50`). Default: `:decimals`.

  ## Examples

      iex> PhoenixKit.Utils.Number.format_money(Decimal.new("1234.5"), "USD")
      "$1,234.50"

      iex> PhoenixKit.Utils.Number.format_money(1234.5, "EUR", locale: "de")
      "1.234,50\u00A0€"

      iex> PhoenixKit.Utils.Number.format_money(-5, "usd")
      "-$5.00"

      iex> PhoenixKit.Utils.Number.format_money(1500, "JPY", locale: "ja")
      "¥1,500"

      iex> PhoenixKit.Utils.Number.format_money(0.00003, "USD", max_decimals: 5)
      "$0.00003"

  `nil` and anything else that is not an amount are written as zero.
  """
  @spec format_money(number() | Decimal.t() | nil, String.t(), keyword()) :: String.t()
  def format_money(amount, currency, opts \\ []) when is_binary(currency) do
    code = currency |> String.trim() |> String.upcase()
    min = Keyword.get(opts, :decimals, currency_decimals(code))
    max = max(Keyword.get(opts, :max_decimals, min), min)
    locale = Keyword.get(opts, :locale)

    {sign, digits} =
      case format(money_amount(amount), locale: locale, decimals: max) do
        "-" <> digits -> {"-", digits}
        digits -> {"", digits}
      end

    digits = trim_decimals(digits, elem(separators(locale), 1), max - min)
    symbol = Map.get(@currency_symbols, code, code)

    case money_placement(locale, symbol) do
      :prefix -> sign <> symbol <> digits
      :prefix_space -> sign <> symbol <> @nbsp <> digits
      :suffix -> sign <> digits <> @nbsp <> symbol
    end
  end

  defp currency_decimals(code) when code in @zero_decimal_currencies, do: 0
  defp currency_decimals(code) when code in @three_decimal_currencies, do: 3
  defp currency_decimals(_code), do: 2

  # Drops up to `count` trailing zeros of the fraction, and the mark with
  # them when none is left.
  defp trim_decimals(digits, _mark, 0), do: digits

  defp trim_decimals(digits, mark, count) do
    case String.split(digits, mark, parts: 2) do
      [whole, fraction] ->
        keep = String.length(fraction) - count
        {head, tail} = String.split_at(fraction, keep)
        fraction = head <> String.trim_trailing(tail, "0")
        if fraction == "", do: whole, else: whole <> mark <> fraction

      [whole] ->
        whole
    end
  end

  defp money_placement(locale, symbol) do
    language = money_language(locale)

    cond do
      language in @point_languages ->
        # A code reads as a word: "CHF 5.00", not "CHF5.00".
        if symbol =~ ~r/^[A-Z]{2,}$/, do: :prefix_space, else: :prefix

      language in @prefix_space_languages ->
        :prefix_space

      true ->
        :suffix
    end
  end

  # Anything that is not an amount (nil, NaN, an infinity) is written as zero.
  defp money_amount(%Decimal{} = amount) do
    if Decimal.nan?(amount) or Decimal.inf?(amount), do: 0, else: amount
  end

  defp money_amount(amount) when is_number(amount), do: amount
  defp money_amount(_amount), do: 0

  defp money_language(:current), do: money_language(Gettext.get_locale(PhoenixKitWeb.Gettext))

  defp money_language(locale) when is_binary(locale) do
    case String.trim(locale) do
      "" -> "en"
      trimmed -> trimmed |> String.split(["-", "_"]) |> hd() |> String.downcase()
    end
  end

  defp money_language(_locale), do: "en"

  # {sign, whole digits, fraction digits} or nil for a non-number. A value
  # that rounds to zero carries no sign ("-0.00" reads as a mistake).
  defp number_parts(number, decimals) when is_integer(number) and is_integer(decimals),
    do: number_parts(Decimal.new(number), decimals)

  defp number_parts(number, _decimals) when is_integer(number) do
    {if(number < 0, do: "-", else: ""), Integer.to_string(abs(number)), ""}
  end

  defp number_parts(number, decimals) when is_float(number),
    do: number_parts(Decimal.from_float(number), decimals)

  defp number_parts(%Decimal{} = number, decimals) do
    if Decimal.nan?(number) or Decimal.inf?(number) do
      nil
    else
      rounded = if is_integer(decimals), do: round_exact(number, decimals), else: number
      # The sign is dropped on the struct: `Decimal.abs/1` would round to the
      # context's precision.
      text = Decimal.to_string(%{rounded | sign: 1}, :normal)
      negative = Decimal.negative?(rounded) and not Decimal.eq?(rounded, 0)

      {whole, fraction} =
        case String.split(text, ".", parts: 2) do
          [whole, fraction] -> {whole, fraction}
          [whole] -> {whole, ""}
        end

      # A zero with an exponent (`0E+3`) prints as "0000".
      whole = String.trim_leading(whole, "0")
      whole = if whole == "", do: "0", else: whole

      {if(negative, do: "-", else: ""), whole, fraction}
    end
  end

  defp number_parts(_number, _decimals), do: nil

  # `Decimal.round/3` rounds to the context's precision (28 digits) as well;
  # give it room for every digit the value has.
  defp round_exact(%Decimal{coef: coef, exp: exp} = number, decimals) do
    digits = length(Integer.digits(coef)) + max(exp, 0) + decimals + 1
    context = %{Decimal.Context.get() | precision: max(digits, 28)}
    Decimal.Context.with(context, fn -> Decimal.round(number, decimals) end)
  end

  defp group_thousands(digits, group) do
    digits
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1" <> group)
    |> String.reverse()
  end

  @doc """
  Formats a number with abbreviations (K, M, B).

  ## Examples

      iex> PhoenixKit.Utils.Number.format_short(1_234_567)
      "1.2M"

      iex> PhoenixKit.Utils.Number.format_short(5_432)
      "5.4K"

      iex> PhoenixKit.Utils.Number.format_short(123)
      "123"

      iex> PhoenixKit.Utils.Number.format_short(999_950)
      "1.0M"
  """
  @spec format_short(integer() | nil) :: String.t()
  def format_short(number) when is_integer(number) do
    cond do
      number >= 1_000_000_000 -> abbreviate(number / 1_000_000_000, "B")
      number >= 1_000_000 -> abbreviate(number / 1_000_000, "M")
      number >= 1_000 -> abbreviate(number / 1_000, "K")
      true -> Integer.to_string(number)
    end
  end

  def format_short(_number), do: "0"

  # `"#{1000.0}"` is `"1.0e3"`. A coefficient that rounds to 1000 steps up a
  # suffix (`999_950` is `1.0M`, not `1.0e3K`); billions stay `1000.0B`.
  defp abbreviate(value, suffix) do
    {text, suffix} =
      value
      |> Float.round(1)
      |> :erlang.float_to_binary(decimals: 1)
      |> carry_suffix(suffix)

    text <> suffix
  end

  defp carry_suffix("1000.0", "K"), do: {"1.0", "M"}
  defp carry_suffix("1000.0", "M"), do: {"1.0", "B"}
  defp carry_suffix(text, suffix), do: {text, suffix}

  @doc """
  Formats a number as a percentage.

  ## Examples

      iex> PhoenixKit.Utils.Number.format_percentage(95.5)
      "95.5%"

      iex> PhoenixKit.Utils.Number.format_percentage(100)
      "100%"

      iex> PhoenixKit.Utils.Number.format_percentage(nil)
      "0%"
  """
  @spec format_percentage(float() | integer() | nil) :: String.t()
  def format_percentage(rate) when is_float(rate) do
    "#{:erlang.float_to_binary(rate, decimals: 1)}%"
  end

  def format_percentage(rate) when is_integer(rate) do
    "#{rate}%"
  end

  def format_percentage(_), do: "0%"

  # Ten to the twelfth: wide enough for any quantity, price or measurement a
  # form takes, narrow enough that a pasted "1e1000000"-class string never
  # reaches arithmetic. `parse_decimal/2` rejects anything at or above it.
  @magnitude_ceiling Decimal.new("1000000000000")

  # Longer than any number a form field legitimately holds (sign, twelve
  # integer digits with grouping, a long fraction). Anything beyond is
  # rejected before a single regex runs: the parse is linear in the input,
  # and an 8 MB text field is a cheap way to burn seconds of scheduler time.
  @max_text_length 64

  @doc """
  Parses a number a person typed into a form field — the counterpart of
  `PhoenixKitWeb.Components.Core.DecimalInput.decimal_input/1`.

  Keyboards in most of Europe produce a decimal COMMA, browsers and
  `Decimal.parse/1` want a dot, and `Decimal.parse/1` alone returns
  whatever prefix it could read (`"2,5"` silently became `2`). This
  function takes the text as a person meant it and returns a normalized
  `Decimal` or a reason:

    * a dot or a comma is the decimal point (`"2.5"`, `"2,5"`, `",5"`);
    * spaces (no-break, thin and narrow no-break spaces too) around the
      number are ignored; inside it they are thousands grouping of the
      integer part and are dropped (`"1 234,56"`) — like the separators
      below, only between 3-digit groups, so `"12 34"` and `"1,5 25"` are
      `:invalid` rather than silently merged; tabs and line breaks are not
      spaces — a value pasted with one is `:invalid`;
    * with both a dot and a comma present, the LAST one is the decimal
      point and the other is grouping (`"1.234,56"`, `"1,234.56"`);
    * one kind repeated is grouping (`"1,234,567"`);
    * an optional leading sign; nothing else — exponents (`"1e9"`), `NaN`,
      `Infinity`, hex, stray letters are all `{:error, :invalid}`;
    * blank (or `nil`) is `{:error, :empty}`, so a caller can tell "left
      empty" from "typed garbage";
    * more than #{@max_text_length} bytes is `{:error, :invalid}` without
      further inspection;
    * integers, floats and decimals pass straight through as a `Decimal`.

  The result has no trailing fraction zeros (`"2.500"` → `2.5`) and no
  exponent (`"10"` stays `10`, never `1E+1`), so it compares with `==`
  against `Decimal.new/1` of the same text and prints plainly everywhere;
  a zero is always unsigned — `"-0"` → `0`.

  ## Options

    * `:min` / `:max` — any number shape (`0`, `"0.25"`, `Decimal`); a value
      outside them is `{:error, :below_min}` / `{:error, :above_max}`,
      never clamped. A magnitude of 10¹² or more is `{:error, :above_max}`
      even without `:max`.

  ## Examples

      iex> PhoenixKit.Utils.Number.parse_decimal("2,5")
      {:ok, Decimal.new("2.5")}

      iex> PhoenixKit.Utils.Number.parse_decimal("1 234,56")
      {:ok, Decimal.new("1234.56")}

      iex> PhoenixKit.Utils.Number.parse_decimal("")
      {:error, :empty}

      iex> PhoenixKit.Utils.Number.parse_decimal("1e9")
      {:error, :invalid}

      iex> PhoenixKit.Utils.Number.parse_decimal("-1", min: 0)
      {:error, :below_min}
  """
  @type parse_error :: :empty | :invalid | :below_min | :above_max
  @spec parse_decimal(term(), keyword()) :: {:ok, Decimal.t()} | {:error, parse_error()}
  def parse_decimal(raw, opts \\ [])

  def parse_decimal(nil, _opts), do: {:error, :empty}

  def parse_decimal(raw, _opts) when is_binary(raw) and byte_size(raw) > @max_text_length,
    do: {:error, :invalid}

  def parse_decimal(raw, opts) when is_binary(raw) do
    with {:ok, normalized} <- normalize_decimal_text(raw),
         true <- Regex.match?(~r/^[+-]?(\d+(\.\d*)?|\.\d+)$/, normalized) || :invalid,
         {decimal, ""} <- Decimal.parse(normalized) do
      bound(plain_normalize(decimal), opts)
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  def parse_decimal(%Decimal{} = decimal, opts) do
    if Decimal.nan?(decimal) or Decimal.inf?(decimal),
      do: {:error, :invalid},
      else: bound(plain_normalize(decimal), opts)
  end

  def parse_decimal(n, opts) when is_integer(n), do: bound(Decimal.new(n), opts)
  def parse_decimal(n, opts) when is_float(n), do: parse_decimal(Decimal.from_float(n), opts)
  def parse_decimal(_other, _opts), do: {:error, :invalid}

  @doc """
  Same as `parse_decimal/2`, returning the `Decimal` or raising
  `ArgumentError` with the reason.
  """
  @spec parse_decimal!(term(), keyword()) :: Decimal.t()
  def parse_decimal!(raw, opts \\ []) do
    case parse_decimal(raw, opts) do
      {:ok, decimal} -> decimal
      {:error, reason} -> raise ArgumentError, "not a decimal (#{reason}): #{inspect(raw)}"
    end
  end

  @doc """
  Renders a number the way `decimal_input/1` shows it: a normalized plain
  string (`2.5`, `1000`, never `1E+3` or `2.500`), `""` for `nil`, and a
  binary unchanged — so the raw text a person typed round-trips through a
  re-render exactly as typed.

  ## Examples

      iex> PhoenixKit.Utils.Number.format_decimal(Decimal.new("2.500"))
      "2.5"

      iex> PhoenixKit.Utils.Number.format_decimal(nil)
      ""

      iex> PhoenixKit.Utils.Number.format_decimal("2,5")
      "2,5"
  """
  @spec format_decimal(term()) :: String.t()
  def format_decimal(nil), do: ""
  def format_decimal(text) when is_binary(text), do: text
  def format_decimal(%Decimal{} = d), do: Decimal.to_string(plain_normalize(d), :normal)
  def format_decimal(n) when is_integer(n), do: Integer.to_string(n)
  def format_decimal(n) when is_float(n), do: format_decimal(Decimal.from_float(n))
  def format_decimal(other), do: to_string(other)

  # `Decimal.normalize/1` strips trailing zeros from BOTH sides — "2.500"
  # becomes 2.5, but "10" becomes 1E+1: a different struct from
  # `Decimal.new("10")` (equal under `Decimal.equal?/2`, not under `==`),
  # and `to_string/1`, `JSON` and Postgres text casts all print the
  # exponent form. Trailing fraction zeros go; integer digits stay put.
  # NaN/Infinity carry `exp: 0`, so the guard never fires for them.
  defp plain_normalize(%Decimal{} = d) do
    case Decimal.normalize(d) do
      %Decimal{exp: exp, coef: coef} = n when exp > 0 ->
        %Decimal{n | coef: coef * Integer.pow(10, exp), exp: 0}

      n ->
        n
    end
  end

  # Space characters (ASCII, no-break, thin, narrow no-break) are folded to
  # one ASCII space and trimmed — tabs and line breaks are not, they mark a
  # bad paste; then the separators are resolved as documented above, and
  # the spaces left inside must group the integer part. Returns the text
  # with a single dot as the decimal point, or `{:error, :invalid}` when a
  # separator or space taken as grouping does not sit between 3-digit
  # groups ("2..5", "1,23,4", "12 34") — that is a typo, not a number.
  defp normalize_decimal_text(raw) do
    text =
      raw
      |> String.replace(~r/[ \x{00A0}\x{2009}\x{202F}]+/u, " ")
      |> String.trim(" ")

    if text == "" do
      {:error, :empty}
    else
      dots = count_char(text, ".")
      commas = count_char(text, ",")

      resolved =
        cond do
          dots > 0 and commas > 0 -> split_mixed(text)
          commas > 1 -> ungroup(text, ",")
          dots > 1 -> ungroup(text, ".")
          true -> {:ok, String.replace(text, ",", ".")}
        end

      with {:ok, resolved} <- resolved, do: ungroup_spaces(resolved)
    end
  end

  # Only the integer part may carry space grouping; a space in the fraction
  # ("1,5 25") means two numbers ran together.
  defp ungroup_spaces(text) do
    case String.split(text, ".", parts: 2) do
      [int, frac] ->
        if String.contains?(frac, " "),
          do: {:error, :invalid},
          else: with({:ok, int} <- ungroup(int, " "), do: {:ok, int <> "." <> frac})

      [int] ->
        ungroup(int, " ")
    end
  end

  # Both kinds present: the last separator typed is the decimal point, the
  # other one must be valid grouping on the integer part.
  defp split_mixed(text) do
    {group, point} =
      if last_index(text, ".") > last_index(text, ","), do: {",", "."}, else: {".", ","}

    case String.split(text, point) do
      [int, frac] -> with {:ok, int} <- ungroup(int, group), do: {:ok, int <> "." <> frac}
      _ -> {:error, :invalid}
    end
  end

  # "1,234,567" → "1234567"; anything but 1–3 leading digits followed by
  # groups of exactly three is not grouping.
  defp ungroup(text, sep) do
    case String.split(text, sep) do
      [head | groups] when groups != [] ->
        if Regex.match?(~r/^[+-]?\d{1,3}$/, head) and
             Enum.all?(groups, &Regex.match?(~r/^\d{3}$/, &1)),
           do: {:ok, String.replace(text, sep, "")},
           else: {:error, :invalid}

      _ ->
        {:ok, text}
    end
  end

  defp count_char(text, char), do: length(:binary.matches(text, char))

  defp last_index(text, char) do
    case :binary.matches(text, char) do
      [] -> -1
      matches -> matches |> List.last() |> elem(0)
    end
  end

  defp bound(decimal, opts) do
    min = opts[:min] && to_decimal!(opts[:min], :min)
    max = opts[:max] && to_decimal!(opts[:max], :max)

    cond do
      min && Decimal.lt?(decimal, min) -> {:error, :below_min}
      max && Decimal.gt?(decimal, max) -> {:error, :above_max}
      Decimal.compare(Decimal.abs(decimal), @magnitude_ceiling) != :lt -> {:error, :above_max}
      true -> {:ok, unsigned_zero(decimal)}
    end
  end

  # `"-0"`, `"-0,0"` and `-0.0` parse to a negative zero, which
  # `format_decimal/1` would echo back into the field as "-0".
  defp unsigned_zero(%Decimal{coef: 0}), do: Decimal.new(0)
  defp unsigned_zero(decimal), do: decimal

  defp to_decimal!(%Decimal{} = d, _opt), do: d
  defp to_decimal!(n, _opt) when is_integer(n), do: Decimal.new(n)
  defp to_decimal!(n, _opt) when is_float(n), do: Decimal.from_float(n)

  defp to_decimal!(text, opt) when is_binary(text) do
    case Decimal.parse(String.trim(text)) do
      {d, ""} -> d
      _ -> raise ArgumentError, "parse_decimal #{opt}: not a number: #{inspect(text)}"
    end
  end

  defp to_decimal!(other, opt),
    do: raise(ArgumentError, "parse_decimal #{opt}: not a number: #{inspect(other)}")
end
