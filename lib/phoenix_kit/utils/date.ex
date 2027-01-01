defmodule PhoenixKit.Utils.Date do
  @moduledoc """
  Date and time formatting utilities for PhoenixKit.

  This module provides robust date and time formatting functionality using Timex,
  supporting various format codes used throughout the PhoenixKit system.

  ## Core Functions

  ### Date Formatting
  - `format_date/2` - Format a date using PHP-style format codes
  - `format_time/2` - Format a time using PHP-style format codes
  - `get_date_examples/1` - Generate example formatted dates
  - `get_time_examples/1` - Generate example formatted times

  ### Format Support

  The module supports the following format codes:

  **Date Formats:**
  - `Y-m-d` - 2025-09-02 (ISO format)
  - `m/d/Y` - 09/02/2025 (US format)
  - `d/m/Y` - 02/09/2025 (European format)
  - `d.m.Y` - 02.09.2025 (German format)
  - `d-m-Y` - 02-09-2025 (Alternative European)
  - `F j, Y` - September 2, 2025 (Long format)

  **Time Formats:**
  - `H:i` - 15:30 (24-hour format)
  - `h:i A` - 3:30 PM (12-hour format with AM/PM)
  - `H:i:s` / `h:i:s A` - the same with seconds (not offered as a site
    setting; `for_viewer/3`'s `seconds: true` uses them)

  ## Usage Examples

      # Format a date
      date = Date.utc_today()
      PhoenixKit.Utils.Date.format_date(date, "F j, Y")
      # => "September 2, 2025"

      # Format a time
      time = Time.utc_now()
      PhoenixKit.Utils.Date.format_time(time, "h:i A")
      # => "3:30 PM"

      # Get examples for all date formats
      PhoenixKit.Utils.Date.get_date_examples(Date.utc_today())
      # => %{"Y-m-d" => "2025-09-02", "F j, Y" => "September 2, 2025", ...}

  ## Country formats

  Wherever a date is shown in "the user's format", a country wins over the
  `date_format` setting: `BeamLabCountries.Formats.format_date/2` writes it the
  way that country does (`09.11.2026` for DE, `11/9/2026` for US). The Settings-aware
  functions without a user follow the viewer of the process
  (`PhoenixKit.Users.FormatCountry`); the ones that take a user follow that
  user. When no country resolves, the `date_format` setting applies as before.
  A format may also be given as `{:country, "DE"}` anywhere a PHP-style format
  string is accepted by `format_date/2`.

  ## Implementation

  This module uses Elixir's built-in Calendar.strftime for robust date/time formatting
  with extensive format support. Month and weekday names go through `strftime/3`,
  which writes them in the current Gettext locale (`month_name/2`,
  `weekday_name/2`); `Calendar.strftime/2` alone writes English.
  """

  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Settings
  alias PhoenixKit.Users.FormatCountry
  alias PhoenixKit.Utils.TimeZone

  @doc """
  Returns current UTC time truncated to second precision.

  Use this for all `:utc_datetime` schema fields to avoid
  `ArgumentError: :utc_datetime expects microseconds to be empty`.

  ## Examples

      iex> PhoenixKit.Utils.Date.utc_now()
      ~U[2026-02-21 14:30:45Z]
  """
  @spec utc_now() :: DateTime.t()
  def utc_now do
    DateTime.utc_now() |> DateTime.truncate(:second)
  end

  @doc """
  The abbreviated month name for `month`, in the current Gettext locale.

  `Calendar.strftime/2`'s `%b` is locale-blind and always yields English, so
  every localized consumer was rebuilding the same twelve-entry gettext table.
  The strings already live in core's catalog with et/ru translations, so this
  is one place to call rather than a new translation burden.

      iex> PhoenixKit.Utils.Date.short_month(1)
      "Jan"
  """
  @spec short_month(1..12) :: String.t()
  def short_month(1), do: gettext("Jan")
  def short_month(2), do: gettext("Feb")
  def short_month(3), do: gettext("Mar")
  def short_month(4), do: gettext("Apr")
  def short_month(5), do: gettext("May")
  def short_month(6), do: gettext("Jun")
  def short_month(7), do: gettext("Jul")
  def short_month(8), do: gettext("Aug")
  def short_month(9), do: gettext("Sep")
  def short_month(10), do: gettext("Oct")
  def short_month(11), do: gettext("Nov")
  def short_month(12), do: gettext("Dec")

  @doc """
  The name of `month` in the current Gettext locale: `"January"` in English,
  `"Jaanuar"` in Estonian. `style: :short` gives `short_month/1`.

  `month` is `1..12`, or anything with a `:month` field (`Date`, `DateTime`,
  `NaiveDateTime`). The full name is the one a calendar heading uses
  (nominative), so it reads right on its own.

  `style: :in_date` is the form the month takes after a day, inside a date:
  the genitive where the language declines it (ru "15 января", uk "15 січня",
  pl "15 stycznia"), lower case where only the heading is capitalised
  (et "15. jaanuar"), and the full name everywhere else. `strftime/3` uses it
  for a `%B` that follows the day.

  The `:short_in_date` style is the same for the short name: ru "15 янв.",
  "3 мая" where `:short` gives the standalone "Янв", "Май"; et "2. märts".
  `strftime/3` uses it for a `%b` that follows the day.

      iex> PhoenixKit.Utils.Date.month_name(1)
      "January"

      iex> PhoenixKit.Utils.Date.month_name(~D[2026-05-03], :short)
      "May"

      iex> Gettext.with_locale(PhoenixKitWeb.Gettext, "ru", fn ->
      ...>   {PhoenixKit.Utils.Date.month_name(1), PhoenixKit.Utils.Date.month_name(1, :in_date)}
      ...> end)
      {"Январь", "января"}
  """
  @spec month_name(1..12 | map(), :full | :short | :in_date | :short_in_date) :: String.t()
  def month_name(month, style \\ :full)
  def month_name(%{month: month}, style), do: month_name(month, style)
  def month_name(month, :short), do: short_month(month)
  def month_name(1, :short_in_date), do: pgettext("short month in a date", "Jan")
  def month_name(2, :short_in_date), do: pgettext("short month in a date", "Feb")
  def month_name(3, :short_in_date), do: pgettext("short month in a date", "Mar")
  def month_name(4, :short_in_date), do: pgettext("short month in a date", "Apr")
  def month_name(5, :short_in_date), do: pgettext("short month in a date", "May")
  def month_name(6, :short_in_date), do: pgettext("short month in a date", "Jun")
  def month_name(7, :short_in_date), do: pgettext("short month in a date", "Jul")
  def month_name(8, :short_in_date), do: pgettext("short month in a date", "Aug")
  def month_name(9, :short_in_date), do: pgettext("short month in a date", "Sep")
  def month_name(10, :short_in_date), do: pgettext("short month in a date", "Oct")
  def month_name(11, :short_in_date), do: pgettext("short month in a date", "Nov")
  def month_name(12, :short_in_date), do: pgettext("short month in a date", "Dec")
  def month_name(1, :in_date), do: pgettext("month in a date", "January")
  def month_name(2, :in_date), do: pgettext("month in a date", "February")
  def month_name(3, :in_date), do: pgettext("month in a date", "March")
  def month_name(4, :in_date), do: pgettext("month in a date", "April")
  def month_name(5, :in_date), do: pgettext("month in a date", "May")
  def month_name(6, :in_date), do: pgettext("month in a date", "June")
  def month_name(7, :in_date), do: pgettext("month in a date", "July")
  def month_name(8, :in_date), do: pgettext("month in a date", "August")
  def month_name(9, :in_date), do: pgettext("month in a date", "September")
  def month_name(10, :in_date), do: pgettext("month in a date", "October")
  def month_name(11, :in_date), do: pgettext("month in a date", "November")
  def month_name(12, :in_date), do: pgettext("month in a date", "December")
  # A context of its own: the full "May" is a different word from the short
  # one in several languages (es "mayo"/"may", it "maggio"/"mag").
  def month_name(1, :full), do: pgettext("month", "January")
  def month_name(2, :full), do: pgettext("month", "February")
  def month_name(3, :full), do: pgettext("month", "March")
  def month_name(4, :full), do: pgettext("month", "April")
  def month_name(5, :full), do: pgettext("month", "May")
  def month_name(6, :full), do: pgettext("month", "June")
  def month_name(7, :full), do: pgettext("month", "July")
  def month_name(8, :full), do: pgettext("month", "August")
  def month_name(9, :full), do: pgettext("month", "September")
  def month_name(10, :full), do: pgettext("month", "October")
  def month_name(11, :full), do: pgettext("month", "November")
  def month_name(12, :full), do: pgettext("month", "December")

  @doc """
  The name of a weekday in the current Gettext locale: `"Monday"` in English,
  `"Esmaspäev"` in Estonian; `style: :short` gives `"Mon"` / `"E"`.

  `day` is ISO numbering (`1` is Monday, `7` is Sunday, as
  `Date.day_of_week/1` returns), or a `Date`, `DateTime` or `NaiveDateTime`.

      iex> PhoenixKit.Utils.Date.weekday_name(1)
      "Monday"

      iex> PhoenixKit.Utils.Date.weekday_name(~D[2026-12-27], :short)
      "Sun"
  """
  @spec weekday_name(1..7 | Elixir.Date.t() | DateTime.t() | NaiveDateTime.t(), :full | :short) ::
          String.t()
  def weekday_name(day, style \\ :full)

  def weekday_name(%{year: _, month: _, day: _} = date, style),
    do: weekday_name(Elixir.Date.day_of_week(date), style)

  def weekday_name(1, :full), do: gettext("Monday")
  def weekday_name(2, :full), do: gettext("Tuesday")
  def weekday_name(3, :full), do: gettext("Wednesday")
  def weekday_name(4, :full), do: gettext("Thursday")
  def weekday_name(5, :full), do: gettext("Friday")
  def weekday_name(6, :full), do: gettext("Saturday")
  def weekday_name(7, :full), do: gettext("Sunday")
  def weekday_name(1, :short), do: gettext("Mon")
  def weekday_name(2, :short), do: gettext("Tue")
  def weekday_name(3, :short), do: gettext("Wed")
  def weekday_name(4, :short), do: gettext("Thu")
  def weekday_name(5, :short), do: gettext("Fri")
  def weekday_name(6, :short), do: gettext("Sat")
  def weekday_name(7, :short), do: gettext("Sun")

  @doc """
  `Calendar.strftime/3` with the month and weekday names in the current
  Gettext locale: `%B`, `%b`, `%A` and `%a` come from `month_name/2` and
  `weekday_name/2` instead of the English ones `Calendar.strftime/2` always
  writes, and `%p` / `%P` from `am_pm/1`. Everything else is
  `Calendar.strftime/3` as is, and `opts` go through to it (an explicit
  `:month_names` and the like win).

  A `%B` that follows the day of the month (`%d`, `%-d`, `%_d`; no other
  `%B` between them) is written in the `:in_date` form, so a declining
  language reads as a date: ru `"%-d %B %Y"` gives "15 января 2024", where a
  heading's `"%B %Y"` gives "Январь 2024". A `%b` after the day (no `%B`
  between them) takes the `:short_in_date` form the same way: ru
  `"%d %b %Y"` gives "03 мая 2026". `in_date: false` keeps the standalone
  names for every `%B` and `%b`; `in_date: true` uses the date forms for
  every one. English is the same either way.

  The value is formatted as given; to show a moment in someone's time zone,
  see `for_viewer/3`.

      iex> PhoenixKit.Utils.Date.strftime(~D[2026-03-02], "%A, %-d %B %Y")
      "Monday, 2 March 2026"

      iex> Gettext.with_locale(PhoenixKitWeb.Gettext, "et", fn ->
      ...>   PhoenixKit.Utils.Date.strftime(~D[2026-03-02], "%a %-d. %b")
      ...> end)
      "E 2. märts"

      iex> Gettext.with_locale(PhoenixKitWeb.Gettext, "ru", fn ->
      ...>   PhoenixKit.Utils.Date.strftime(~D[2024-01-15], "%-d %B %Y")
      ...> end)
      "15 января 2024"
  """
  @spec strftime(map(), String.t(), keyword()) :: String.t()
  def strftime(value, format, opts \\ []) do
    {in_date, opts} = Keyword.pop(opts, :in_date, :auto)

    names = [
      day_of_week_names: &weekday_name(&1, :full),
      abbreviated_day_of_week_names: &weekday_name(&1, :short),
      am_pm_names: &am_pm/1
    ]

    format
    |> month_runs(in_date, opts)
    |> Enum.map_join(fn {run, style} ->
      run_names = [
        {:month_names, &month_name(&1, style)},
        {:abbreviated_month_names, &month_name(&1, short_style(style))} | names
      ]

      Calendar.strftime(value, run, Keyword.merge(run_names, opts))
    end)
  end

  # A directive: `%`, one padding flag, a width and one conversion (`%%`
  # and `%1%` included), as `Calendar.strftime/3` reads it.
  @directive ~r/%[-_0]?\d*[a-zA-Z%]/

  # The preferred formats `%c`, `%x` and `%X` stand for, when given.
  @preferred %{"%c" => :preferred_datetime, "%x" => :preferred_date, "%X" => :preferred_time}

  # The format cut into runs that each hold at most one month name (`%B` or
  # `%b`), with the style that run's name takes: `:in_date` when a day
  # directive comes before it, since the previous `%B` (a `%b` passes the
  # day on). Each run is a whole format of its own, so a directive is never
  # cut in half.
  defp month_runs(format, in_date, opts) when is_binary(format) do
    {runs, run, day?} =
      format
      |> tokens(opts, 2)
      |> Enum.reduce({[], "", false}, fn token, {runs, run, day?} ->
        cond do
          # A `%B` takes the day with it; a `%b` leaves it for a later `%B`,
          # which read it before `%b` had a date form of its own.
          month_directive?(token) ->
            keep_day? = day? and short_month_directive?(token)
            {[{run <> token, month_style(in_date, day?)} | runs], "", keep_day?}

          day_directive?(token) ->
            {runs, run <> token, true}

          true ->
            {runs, run <> token, day?}
        end
      end)

    runs = if run == "" and runs != [], do: runs, else: [{run, month_style(in_date, day?)} | runs]
    Enum.reverse(runs)
  end

  defp month_runs(format, in_date, _opts), do: [{format, month_style(in_date, false)}]

  # The format's tokens, a given `%c` / `%x` / `%X` spelled out (Calendar
  # would format it with one run's month names, wherever its `%B` sits).
  defp tokens(format, opts, depth) do
    @directive
    |> Regex.split(format, include_captures: true, trim: true)
    |> Enum.flat_map(fn token ->
      with true <- depth > 0,
           {:ok, key} <- Map.fetch(@preferred, token),
           preferred when is_binary(preferred) <- Keyword.get(opts, key) do
        tokens(preferred, opts, depth - 1)
      else
        _ -> [token]
      end
    end)
  end

  defp month_directive?(token), do: Regex.match?(~r/^%[-_0]?\d*[Bb]$/, token)
  defp short_month_directive?(token), do: String.ends_with?(token, "b")
  defp day_directive?(token), do: Regex.match?(~r/^%[-_0]?\d*d$/, token)

  defp month_style(:auto, day?), do: if(day?, do: :in_date, else: :full)
  defp month_style(true, _day?), do: :in_date
  defp month_style(_flag, _day?), do: :full

  defp short_style(:in_date), do: :short_in_date
  defp short_style(_style), do: :short

  @doc """
  The translated "AM" or "PM" for `:am` / `:pm`, as the catalog gives it
  (Spanish `"p. m."`, say) — this function changes no case. `strftime/3`
  hands it to `Calendar.strftime/3` as `am_pm_names`, which upper-cases it
  for `%p` and lower-cases it for `%P`.

      iex> PhoenixKit.Utils.Date.am_pm(:pm)
      "PM"
  """
  @spec am_pm(:am | :pm) :: String.t()
  def am_pm(:am), do: pgettext("time of day", "AM")
  def am_pm(:pm), do: pgettext("time of day", "PM")

  @doc """
  A short, localized day and month — "3 Oct" in English, "3. okt" in
  Estonian, "3 мая" in Russian. The order and punctuation come from the
  translation of `"%{day} %{month}"`, so each language writes it its own
  way; the month is in its `:short_in_date` form (`month_name/2`).

  Accepts a `Date`, `DateTime` or `NaiveDateTime`; `nil` gives `""`.
  """
  @spec short(Elixir.Date.t() | DateTime.t() | NaiveDateTime.t() | nil) :: String.t()
  def short(nil), do: ""

  def short(%{day: day, month: month}) do
    gettext("%{day} %{month}", day: day, month: month_name(month, :short_in_date))
  end

  @doc """
  `short/1` with the year — "3 Oct 2026". Translated from
  `"%{day} %{month} %{year}"`.
  """
  @spec short_with_year(Elixir.Date.t() | DateTime.t() | NaiveDateTime.t() | nil) :: String.t()
  def short_with_year(nil), do: ""

  def short_with_year(%{day: day, month: month, year: year}) do
    gettext("%{day} %{month} %{year}",
      day: day,
      month: month_name(month, :short_in_date),
      year: year
    )
  end

  @doc """
  How long ago `datetime` was, in the current Gettext locale: "just now",
  "5m ago", "3h ago", "2d ago", and from a week back the date itself
  (`short/1`, with the year when it is not this year's).

  The `:long` style writes the words out, in the plural form the count needs:
  "5 minutes ago", "1 hour ago", "2 days ago" (ru "5 минут назад"). "just
  now" and the date from a week back are the same in both styles.

  `nil` gives `""`.

      iex> PhoenixKit.Utils.Date.ago(DateTime.add(DateTime.utc_now(), -3 * 3600), :long)
      "3 hours ago"
  """
  @spec ago(DateTime.t() | nil, :short | :long) :: String.t()
  def ago(datetime, style \\ :short)
  def ago(nil, _style), do: ""

  def ago(%DateTime{} = datetime, style) when style in [:short, :long] do
    now = DateTime.utc_now()
    seconds = DateTime.diff(now, datetime)

    cond do
      seconds < 60 -> gettext("just now")
      seconds < 604_800 -> ago_text(seconds, style)
      datetime.year == now.year -> short(datetime)
      true -> short_with_year(datetime)
    end
  end

  defp ago_text(seconds, :short) do
    cond do
      seconds < 3600 -> gettext("%{n}m ago", n: div(seconds, 60))
      seconds < 86_400 -> gettext("%{n}h ago", n: div(seconds, 3600))
      true -> gettext("%{n}d ago", n: div(seconds, 86_400))
    end
  end

  defp ago_text(seconds, :long) do
    cond do
      seconds < 3600 ->
        ngettext("%{count} minute ago", "%{count} minutes ago", div(seconds, 60))

      seconds < 86_400 ->
        ngettext("%{count} hour ago", "%{count} hours ago", div(seconds, 3600))

      true ->
        ngettext("%{count} day ago", "%{count} days ago", div(seconds, 86_400))
    end
  end

  @doc """
  A short, localized "MMM D, YYYY at HH:MM" rendering of a datetime.

  For the places that reached for `Calendar.strftime(dt, "%b %d, %Y at %H:%M")`
  and silently got English month names on a translated page.

  Shown in the site time zone (Settings → `time_zone`); a `NaiveDateTime` is
  read as UTC.
  """
  @spec format_short_datetime(DateTime.t() | NaiveDateTime.t() | nil) :: String.t()
  def format_short_datetime(nil), do: ""

  def format_short_datetime(datetime) do
    datetime = in_site_zone(datetime)

    gettext("%{month} %{day}, %{year} at %{time}",
      month: month_name(datetime.month, :short_in_date),
      day: pad2(datetime.day),
      year: datetime.year,
      time: "#{pad2(datetime.hour)}:#{pad2(datetime.minute)}"
    )
  end

  @doc """
  Today's date in the site time zone (Settings → `time_zone`).
  """
  @spec site_today() :: Date.t()
  def site_today, do: DateTime.utc_now() |> to_site_date()

  @doc """
  The calendar date of a `Date`, `DateTime` or `NaiveDateTime` in the site
  time zone. A `Date` is returned as is; a `NaiveDateTime` is read as UTC.
  """
  @spec to_site_date(Date.t() | DateTime.t() | NaiveDateTime.t()) :: Date.t()
  def to_site_date(%Date{} = date), do: date

  def to_site_date(value) do
    case in_site_zone(value) do
      %DateTime{} = dt -> DateTime.to_date(dt)
      %NaiveDateTime{} = naive -> NaiveDateTime.to_date(naive)
    end
  end

  defp pad2(n), do: String.pad_leading(to_string(n), 2, "0")

  @doc """
  Formats a date according to the specified format string.

  `"F j, Y"` writes the month name in the current Gettext locale
  (`strftime/3`): "January 15, 2024" in English, "Jaanuar 15, 2024" in
  Estonian. The other formats are digits only.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_date(~D[2024-01-15], "Y-m-d")
      "2024-01-15"

      iex> PhoenixKit.Utils.Date.format_date(~D[2024-01-15], "m/d/Y")
      "01/15/2024"

      iex> PhoenixKit.Utils.Date.format_date(~D[2024-01-15], "F j, Y")
      "January 15, 2024"
  """
  def format_date(date, {:country, code}) do
    BeamLabCountries.Formats.format_date(code, date) || format_date(date, "Y-m-d")
  end

  def format_date(date, format) do
    strftime_format = convert_php_to_strftime(format, :date)
    strftime(date, strftime_format)
  end

  @doc """
  Formats a time according to the specified format string.

  The AM/PM of `h:i A` stays English: the date-time field writes and reads
  this text back (`DateTimeInput` and its hook), and only English AM/PM are
  read. A page that shows a time without reading it back can use
  `strftime/3`, whose `%p` is translated.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_time(~T[15:30:00], "H:i")
      "15:30"

      iex> PhoenixKit.Utils.Date.format_time(~T[15:30:00], "h:i A")
      "3:30 PM"
  """
  def format_time(time, format) do
    strftime_format = convert_php_to_strftime(format, :time)
    Calendar.strftime(time, strftime_format)
  end

  # Convert PHP-style format strings to strftime format strings
  defp convert_php_to_strftime(format, :date) do
    case format do
      "Y-m-d" -> "%Y-%m-%d"
      "m/d/Y" -> "%m/%d/%Y"
      "d/m/Y" -> "%d/%m/%Y"
      "d.m.Y" -> "%d.%m.%Y"
      "d.m" -> "%d.%m"
      "d-m-Y" -> "%d-%m-%Y"
      "F j, Y" -> "%B %-d, %Y"
      # Default to Y-m-d format
      _ -> "%Y-%m-%d"
    end
  end

  # Convert PHP-style time format strings to strftime format strings
  defp convert_php_to_strftime(format, :time) do
    case format do
      "H:i" -> "%H:%M"
      "h:i A" -> "%I:%M %p"
      "H:i:s" -> "%H:%M:%S"
      "h:i:s A" -> "%I:%M:%S %p"
      # Default to 24-hour format
      _ -> "%H:%M"
    end
  end

  @doc """
  Generates example formatted dates for all supported formats.

  Returns a map with format codes as keys and formatted examples as values.
  Useful for generating dropdown options and previews.

  ## Examples

      iex> PhoenixKit.Utils.Date.get_date_examples(~D[2024-01-15])
      %{
        "Y-m-d" => "2024-01-15",
        "m/d/Y" => "01/15/2024",
        "d/m/Y" => "15/01/2024",
        "d.m.Y" => "15.01.2024",
        "d-m-Y" => "15-01-2024",
        "F j, Y" => "January 15, 2024"
      }
  """
  def get_date_examples(date) do
    %{
      "Y-m-d" => format_date(date, "Y-m-d"),
      "m/d/Y" => format_date(date, "m/d/Y"),
      "d/m/Y" => format_date(date, "d/m/Y"),
      "d.m.Y" => format_date(date, "d.m.Y"),
      "d-m-Y" => format_date(date, "d-m-Y"),
      "F j, Y" => format_date(date, "F j, Y")
    }
  end

  @doc """
  Generates example formatted times for all supported formats.

  Returns a map with format codes as keys and formatted examples as values.
  Useful for generating dropdown options and previews.

  ## Examples

      iex> PhoenixKit.Utils.Date.get_time_examples(~T[15:30:00])
      %{
        "H:i" => "15:30",
        "h:i A" => "3:30 PM"
      }
  """
  def get_time_examples(time) do
    %{
      "H:i" => format_time(time, "H:i"),
      "h:i A" => format_time(time, "h:i A")
    }
  end

  @doc """
  Formats a datetime (NaiveDateTime) according to the specified date format.

  Extracts the date part and formats it using format_date/2.
  Returns "Never" for nil values.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_datetime(~N[2024-01-15 15:30:00], "F j, Y")
      "January 15, 2024"

      iex> PhoenixKit.Utils.Date.format_datetime(nil, "Y-m-d")
      "Never"
  """
  def format_datetime(nil, _format), do: gettext("Never")

  def format_datetime(datetime, format) do
    date = NaiveDateTime.to_date(datetime)
    format_date(date, format)
  end

  @doc """
  Gets all supported date format options with dynamic examples.

  Returns a list of {label, format_code} tuples suitable for dropdown menus.
  Each label includes the format description and a current date example.

  ## Examples

      iex> PhoenixKit.Utils.Date.get_date_format_options()
      [
        {"YYYY-MM-DD (2025-09-02)", "Y-m-d"},
        {"MM/DD/YYYY (09/02/2025)", "m/d/Y"},
        # ... more formats
      ]
  """
  def get_date_format_options do
    today = Date.utc_today()
    date_examples = get_date_examples(today)

    [
      {"YYYY-MM-DD (#{date_examples["Y-m-d"]})", "Y-m-d"},
      {"MM/DD/YYYY (#{date_examples["m/d/Y"]})", "m/d/Y"},
      {"DD/MM/YYYY (#{date_examples["d/m/Y"]})", "d/m/Y"},
      {"DD.MM.YYYY (#{date_examples["d.m.Y"]})", "d.m.Y"},
      {"DD-MM-YYYY (#{date_examples["d-m-Y"]})", "d-m-Y"},
      {"Month Day, Year (#{date_examples["F j, Y"]})", "F j, Y"}
    ]
  end

  @doc """
  Gets all supported time format options with dynamic examples.

  Returns a list of {label, format_code} tuples suitable for dropdown menus.
  Each label includes the format description and a current time example.

  ## Examples

      iex> PhoenixKit.Utils.Date.get_time_format_options()
      [
        {"24 Hour (15:30)", "H:i"},
        {"12 Hour (3:30 PM)", "h:i A"}
      ]
  """
  def get_time_format_options do
    now = Time.utc_now()
    time_examples = get_time_examples(now)

    [
      {"24 Hour (#{time_examples["H:i"]})", "H:i"},
      {"12 Hour (#{time_examples["h:i A"]})", "h:i A"}
    ]
  end

  ## Country formats
  ## The country, when one resolves, replaces the `date_format` setting.

  @doc """
  The date format the viewer of this process reads: `{:country, code}` when the
  viewer's country (or the site default) is known, else `setting_format`, the
  site-wide `date_format`.
  """
  @spec viewer_date_format(String.t()) :: String.t() | {:country, String.t()}
  def viewer_date_format(setting_format),
    do: country_format(FormatCountry.viewer(), setting_format)

  @doc """
  As `viewer_date_format/1`, for `user` instead of the viewer.
  """
  @spec user_date_format(PhoenixKit.Users.Auth.User.t() | term(), String.t()) ::
          String.t() | {:country, String.t()}
  def user_date_format(user, setting_format),
    do: country_format(FormatCountry.for_user(user), setting_format)

  defp country_format(nil, setting_format), do: setting_format
  defp country_format(code, _setting_format), do: {:country, code}

  ## Settings-Aware Functions
  ## These functions automatically load format preferences from Settings.
  ## An instant (a `DateTime`, or a `NaiveDateTime`, read as UTC) is shown in
  ## the site time zone (Settings → `time_zone`); a `Date` or a `Time` has no
  ## instant to move and is formatted as given.

  @doc """
  Formats a datetime using the user's date format preference from Settings.

  Automatically loads the date_format setting and applies it to the datetime,
  in the site time zone — 23:30 UTC on a site in UTC+3 is the next day.
  Returns "Never" for nil values.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_datetime_with_user_format(~N[2024-01-15 15:30:00])
      "January 15, 2024"  # If user has "F j, Y" format selected

      iex> PhoenixKit.Utils.Date.format_datetime_with_user_format(nil)
      "Never"
  """
  def format_datetime_with_user_format(datetime) do
    date_format = viewer_date_format(Settings.get_setting("date_format", "Y-m-d"))
    format_datetime(in_site_zone(datetime), date_format)
  end

  @doc """
  Formats a date using the user's date format preference from Settings.

  Automatically loads the date_format setting and applies it to the date. A
  `DateTime` or `NaiveDateTime` gives its date in the site time zone.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_date_with_user_format(~D[2024-01-15])
      "January 15, 2024"  # If user has "F j, Y" format selected
  """
  def format_date_with_user_format(date) do
    date_format = viewer_date_format(Settings.get_setting("date_format", "Y-m-d"))
    format_date(in_site_zone(date), date_format)
  end

  @doc """
  Formats a time using the user's time format preference from Settings.
  Automatically loads the time_format setting and applies it to the time. A
  `DateTime` or `NaiveDateTime` gives its time in the site time zone.
  ## Examples
      iex> PhoenixKit.Utils.Date.format_time_with_user_format(~T[15:30:00])
      "3:30 PM"  # If user has "h:i A" format selected
  """
  def format_time_with_user_format(time) do
    time_format = Settings.get_setting("time_format", "H:i")
    format_time(in_site_zone(time), time_format)
  end

  @doc """
  Formats a datetime (NaiveDateTime or DateTime) showing both date and time
  according to the specified date and time formats.

  Returns "Never" for nil values.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_datetime_full(~N[2024-01-15 15:30:00], "F j, Y", "h:i A")
      "January 15, 2024 3:30 PM"

      iex> PhoenixKit.Utils.Date.format_datetime_full(nil, "Y-m-d", "H:i")
      "Never"
  """
  def format_datetime_full(nil, _date_format, _time_format), do: gettext("Never")

  def format_datetime_full(datetime, date_format, time_format) do
    date = NaiveDateTime.to_date(datetime)
    time = NaiveDateTime.to_time(datetime)
    formatted_date = format_date(date, date_format)
    formatted_time = format_time(time, time_format)
    "#{formatted_date} #{formatted_time}"
  end

  @doc """
  Formats a datetime showing both date and time using user preferences from Settings.

  Automatically loads date_format and time_format settings and applies them,
  in the site time zone. Returns "Never" for nil values.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_datetime_full_with_user_format(~N[2024-01-15 15:30:00])
      "January 15, 2024 3:30 PM"  # If user has "F j, Y" and "h:i A" formats selected

      iex> PhoenixKit.Utils.Date.format_datetime_full_with_user_format(nil)
      "Never"
  """
  def format_datetime_full_with_user_format(datetime) do
    date_format = viewer_date_format(Settings.get_setting("date_format", "Y-m-d"))
    time_format = Settings.get_setting("time_format", "H:i")
    format_datetime_full(in_site_zone(datetime), date_format, time_format)
  end

  @doc """
  A moment as `viewer` reads it: in the viewer's time zone (their own
  `user_timezone`, else the site's `time_zone`), written in the site's
  `date_format` (or the viewer's country format, see "Country formats" above)
  and `time_format`, month names in the current Gettext locale.

  The one call for a timestamp on a page, in place of `Calendar.strftime/2`
  on a stored UTC value. Settings are read through the cache, so it is fine
  once per row.

  `viewer` is a `PhoenixKit.Users.Auth.Scope`, a user, or `nil` (the site
  zone and the process viewer's format). `at` is a `DateTime`, or a
  `NaiveDateTime` read as UTC; `nil` gives the `:empty` text.

  ## Options

    * `:as` — what to write (default `:datetime`):
      * `:datetime` — date and time, `"2026-12-30 14:05"`
      * `:date` — the date alone
      * `:time` — the time of day alone
      * `:short` — the time alone when the moment falls on the viewer's
        today, else the date; for a list column
    * `:seconds` — add seconds to the time (default `false`)
    * `:empty` — the text for `nil` (default `""`; pages often want `"—"`)

  ## Examples

      Date.for_viewer(order.inserted_at, socket.assigns.phoenix_kit_current_scope)
      #=> "30.12.2026 16:05" for a viewer in Tallinn on a DE-format site

      Date.for_viewer(run.started_at, scope, as: :time, seconds: true)
      #=> "16:05:09"

      Date.for_viewer(nil, scope, empty: "—")
      #=> "—"
  """
  @spec for_viewer(DateTime.t() | NaiveDateTime.t() | nil, term(), keyword()) :: String.t()
  def for_viewer(at, viewer, opts \\ [])

  def for_viewer(nil, _viewer, opts), do: Keyword.get(opts, :empty, "")

  def for_viewer(at, viewer, opts) do
    zone = viewer_zone(viewer)
    local = in_zone(at, zone)

    case Keyword.get(opts, :as, :datetime) do
      :datetime -> viewer_date(local, viewer) <> " " <> viewer_time(local, opts)
      :date -> viewer_date(local, viewer)
      :time -> viewer_time(local, opts)
      :short -> short_for_viewer(local, zone, viewer, opts)
    end
  end

  defp short_for_viewer(local, zone, viewer, opts) do
    today = DateTime.utc_now() |> in_zone(zone) |> to_calendar_date()

    if to_calendar_date(local) == today,
      do: viewer_time(local, opts),
      else: viewer_date(local, viewer)
  end

  defp to_calendar_date(%DateTime{} = dt), do: DateTime.to_date(dt)
  defp to_calendar_date(%NaiveDateTime{} = naive), do: NaiveDateTime.to_date(naive)

  # `TimeZone.for_viewer/1`'s choice, with the site zone read through the
  # cache (`for_viewer/1` reads it uncached, once per call).
  defp viewer_zone(%PhoenixKit.Users.Auth.Scope{user: user}), do: viewer_zone(user)

  defp viewer_zone(%{} = user) do
    case Map.get(user, :user_timezone) do
      value when is_binary(value) and value != "" -> value
      _ -> site_time_zone()
    end
  end

  defp viewer_zone(_viewer), do: site_time_zone()

  defp viewer_date(local, viewer) do
    setting = Settings.get_setting_cached("date_format", "Y-m-d")

    format =
      case viewer_user(viewer) do
        nil -> viewer_date_format(setting)
        user -> user_date_format(user, setting)
      end

    format_date(local, format)
  end

  defp viewer_user(%PhoenixKit.Users.Auth.Scope{user: user}), do: user
  defp viewer_user(%PhoenixKit.Users.Auth.User{} = user), do: user
  defp viewer_user(_viewer), do: nil

  defp viewer_time(local, opts) do
    format = Settings.get_setting_cached("time_format", "H:i")

    format =
      if Keyword.get(opts, :seconds, false), do: with_seconds(format), else: format

    strftime(local, convert_php_to_strftime(format, :time))
  end

  defp with_seconds("h:i A"), do: "h:i:s A"
  defp with_seconds("h:i:s A"), do: "h:i:s A"
  defp with_seconds(_format), do: "H:i:s"

  @doc """
  Formats a datetime using the user's timezone and date format preferences.

  Takes a user struct and uses their personal timezone preference if set,
  otherwise falls back to system timezone, and finally UTC as last resort.

  ## Examples

      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_datetime_with_user_timezone(~N[2024-01-15 15:30:00], user)
      "January 15, 2024"  # If user has "F j, Y" format selected

      iex> user = %User{user_timezone: nil}  # Falls back to system timezone
      iex> PhoenixKit.Utils.Date.format_datetime_with_user_timezone(~N[2024-01-15 15:30:00], user)
      "2024-01-15"  # System default format
  """
  def format_datetime_with_user_timezone(datetime, user) do
    date_format = user_date_format(user, Settings.get_setting("date_format", "Y-m-d"))
    format_datetime_with_timezone(datetime, date_format, user)
  end

  @doc """
  Formats a date using the user's timezone and date format preferences.

  Takes a user struct and uses their personal timezone preference if set,
  otherwise falls back to system timezone.

  ## Examples

      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_date_with_user_timezone(~D[2024-01-15], user)
      "January 15, 2024"  # If user has "F j, Y" format selected
  """
  def format_date_with_user_timezone(date, user) do
    date_format = user_date_format(user, Settings.get_setting("date_format", "Y-m-d"))
    format_date_with_timezone(date, date_format, user)
  end

  @doc """
  Formats a time using the user's timezone and time format preferences.

  Takes a user struct and uses their personal timezone preference if set,
  otherwise falls back to system timezone.

  ## Examples

      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_time_with_user_timezone(~T[15:30:00], user)
      "3:30 PM"  # If user has "h:i A" format selected
  """
  def format_time_with_user_timezone(time, user) do
    time_format = Settings.get_setting("time_format", "H:i")
    format_time_with_timezone(time, time_format, user)
  end

  # Private helper function to handle timezone conversion and formatting
  defp format_datetime_with_timezone(datetime, format, user) do
    case datetime do
      nil ->
        gettext("Never")

      %NaiveDateTime{} = naive_dt ->
        # Convert NaiveDateTime to UTC DateTime first, then shift timezone
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone(utc_datetime, user)
        format_datetime(shifted_datetime, format)

      %DateTime{} = dt ->
        # Already a DateTime, shift to user timezone
        shifted_datetime = shift_to_user_timezone(dt, user)
        format_datetime(shifted_datetime, format)

      _ ->
        # Fallback for other types
        format_datetime(datetime, format)
    end
  end

  # Private helper function to handle timezone conversion for dates
  defp format_date_with_timezone(date, format, user) do
    case date do
      %Date{} = d ->
        # Pure dates don't need timezone conversion
        format_date(d, format)

      %NaiveDateTime{} = naive_dt ->
        # Convert to user's timezone first, then extract date
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone(utc_datetime, user)
        format_date(DateTime.to_date(shifted_datetime), format)

      %DateTime{} = dt ->
        # Shift to user timezone, then extract date
        shifted_datetime = shift_to_user_timezone(dt, user)
        format_date(DateTime.to_date(shifted_datetime), format)

      _ ->
        # Fallback
        format_date(date, format)
    end
  end

  # Private helper function to handle timezone conversion for times
  defp format_time_with_timezone(time, format, user) do
    case time do
      %Time{} = t ->
        # Pure times don't have timezone context
        format_time(t, format)

      %NaiveDateTime{} = naive_dt ->
        # Convert to user's timezone first, then extract time
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone(utc_datetime, user)
        format_time(DateTime.to_time(shifted_datetime), format)

      %DateTime{} = dt ->
        # Shift to user timezone, then extract time
        shifted_datetime = shift_to_user_timezone(dt, user)
        format_time(DateTime.to_time(shifted_datetime), format)

      _ ->
        # Fallback
        format_time(time, format)
    end
  end

  # Private helper to shift datetime to user's timezone
  defp shift_to_user_timezone(datetime, user) do
    user_timezone_offset = get_user_timezone(user)
    shift_to_timezone_offset(datetime, user_timezone_offset)
  end

  # Private helper to shift datetime to user's timezone using cached settings
  defp shift_to_user_timezone_cached(datetime, user, settings) do
    user_timezone_offset = get_user_timezone_cached(user, settings)
    shift_to_timezone_offset(datetime, user_timezone_offset)
  end

  # Private helper to apply timezone offset to datetime
  # One choke point for every timestamp the app renders. Handles both an IANA
  # identifier ("Europe/Warsaw", DST applied for the instant being shown) and a
  # pre-IANA numeric offset ("2"), which still shifts by a fixed amount so
  # accounts written before the change keep reading the same.
  #
  # This used to parse with `Integer.parse/1` and require an empty remainder,
  # so `"5.5"` left `".5"`, failed the match, and returned the timestamp
  # unshifted — every UTC+5:30 and +9:30 account was quietly reading UTC.
  defp shift_to_timezone_offset(datetime, timezone), do: TimeZone.shift(datetime, timezone)

  # An instant in the site time zone, for the Settings-aware formatters that
  # take no user. They read the date and time formats from Settings and used
  # to print the stored UTC clock as if it were local. The zone is read like
  # the formats beside it (and like `get_user_timezone/1`), and only for a
  # value that is an instant.
  defp in_site_zone(%struct{} = value) when struct in [DateTime, NaiveDateTime],
    do: in_zone(value, site_time_zone())

  defp in_site_zone(value), do: value

  @doc """
  The site time zone (Settings → `time_zone`): an IANA id (`"Europe/Tallinn"`)
  or a pre-IANA offset in hours (`"0"`, `"2"`, `"-5"`, `"5.5"`), `"0"` when
  nothing (or nothing usable) is set. Ready for `PhoenixKit.Utils.TimeZone.shift/2` and
  `from_wall/2`, and the zone `<.datetime_input>` edits in.
  """
  @spec site_time_zone() :: String.t()
  # Cached, unlike the two format keys: a list renders one formatted instant
  # per row, and the zone is read for each of them on top of the format.
  def site_time_zone do
    # `update_setting/2` does not check the zone. An unusable value is UTC
    # both ways — shown and parsed — and the settings form submits that too.
    Settings.get_setting_cached("time_zone", "0") |> TimeZone.usable()
  end

  # A `NaiveDateTime` is UTC here, as in every other function of this module;
  # a `Date`, a `Time` or anything else has no instant to move and is returned
  # untouched. No zone (`nil`, `""`, `"0"`) means UTC.
  #
  # A `DateTime` in another zone is brought to UTC first: a legacy offset is
  # added to the UTC clock, and `DateTime.add/3` on a non-UTC value needs a
  # time zone database the host may not have configured.
  defp in_zone(%DateTime{time_zone: "Etc/UTC"} = datetime, zone), do: to_zone(datetime, zone)

  defp in_zone(%DateTime{} = datetime, zone) do
    case DateTime.shift_zone(datetime, "Etc/UTC", TimeZone.database()) do
      {:ok, utc} -> to_zone(utc, zone)
      {:error, _reason} -> datetime
    end
  end

  defp in_zone(%NaiveDateTime{} = naive, zone) when zone in [nil, "", "0"], do: naive

  defp in_zone(%NaiveDateTime{} = naive, zone),
    do: naive |> DateTime.from_naive!("Etc/UTC") |> to_zone(zone)

  defp in_zone(value, _zone), do: value

  defp to_zone(utc, zone) when zone in [nil, "", "0"], do: utc
  defp to_zone(utc, zone), do: shift_to_timezone_offset(utc, zone)

  # Cached variant of format_datetime_with_timezone
  defp format_datetime_with_timezone_cached(datetime, format, user, settings) do
    case datetime do
      nil ->
        gettext("Never")

      %NaiveDateTime{} = naive_dt ->
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone_cached(utc_datetime, user, settings)
        format_datetime(shifted_datetime, format)

      %DateTime{} = dt ->
        shifted_datetime = shift_to_user_timezone_cached(dt, user, settings)
        format_datetime(shifted_datetime, format)

      _ ->
        format_datetime(datetime, format)
    end
  end

  # Cached variant of format_date_with_timezone
  defp format_date_with_timezone_cached(date, format, user, settings) do
    case date do
      %Date{} = d ->
        format_date(d, format)

      %NaiveDateTime{} = naive_dt ->
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone_cached(utc_datetime, user, settings)
        format_date(DateTime.to_date(shifted_datetime), format)

      %DateTime{} = dt ->
        shifted_datetime = shift_to_user_timezone_cached(dt, user, settings)
        format_date(DateTime.to_date(shifted_datetime), format)

      _ ->
        format_date(date, format)
    end
  end

  # Cached variant of format_time_with_timezone
  defp format_time_with_timezone_cached(time, format, user, settings) do
    case time do
      %Time{} = t ->
        format_time(t, format)

      %NaiveDateTime{} = naive_dt ->
        utc_datetime = DateTime.from_naive!(naive_dt, "Etc/UTC")
        shifted_datetime = shift_to_user_timezone_cached(utc_datetime, user, settings)
        format_time(DateTime.to_time(shifted_datetime), format)

      %DateTime{} = dt ->
        shifted_datetime = shift_to_user_timezone_cached(dt, user, settings)
        format_time(DateTime.to_time(shifted_datetime), format)

      _ ->
        format_time(time, format)
    end
  end

  @doc """
  Gets the effective timezone for a user.

  Returns the user's personal timezone if set, otherwise falls back to
  system timezone, and finally UTC as last resort.

  ## Examples

      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.get_user_timezone(user)
      "+5"

      iex> user = %User{user_timezone: nil}
      iex> PhoenixKit.Utils.Date.get_user_timezone(user)
      "0"  # System default
  """
  def get_user_timezone(user) do
    case user.user_timezone do
      # Blank is "not set" too: the changeset normalises "" to nil, but a row
      # written around it would otherwise read as UTC instead of the site.
      value when value in [nil, ""] -> Settings.get_setting("time_zone", "0")
      timezone -> timezone
    end
  end

  ## Cache-Optimized Functions
  ## These functions accept pre-loaded settings to eliminate database queries

  @doc """
  Formats a datetime using pre-loaded date format settings (cache-optimized).

  This function accepts pre-loaded settings to avoid database queries,
  providing significant performance improvements when formatting many dates.
  When the settings carry `"time_zone"`, the date is the one in that zone (a
  `NaiveDateTime` is read as UTC); without it, UTC (a `DateTime` in another
  zone is brought to UTC first).

  ## Examples

      iex> settings = %{"date_format" => "F j, Y"}
      iex> PhoenixKit.Utils.Date.format_datetime_with_cached_settings(~N[2024-01-15 15:30:00], settings)
      "January 15, 2024"

      iex> PhoenixKit.Utils.Date.format_datetime_with_cached_settings(nil, %{})
      "Never"
  """
  def format_datetime_with_cached_settings(nil, _settings), do: gettext("Never")

  def format_datetime_with_cached_settings(datetime, settings) do
    date_format = viewer_date_format(Map.get(settings, "date_format", "Y-m-d"))
    date = datetime |> in_zone(Map.get(settings, "time_zone")) |> NaiveDateTime.to_date()
    format_date(date, date_format)
  end

  @doc """
  Formats a date using pre-loaded date format settings (cache-optimized).
  As `format_datetime_with_cached_settings/2`, an instant gives its date in
  `settings["time_zone"]` when the settings carry it.

  ## Examples

      iex> settings = %{"date_format" => "F j, Y"}
      iex> PhoenixKit.Utils.Date.format_date_with_cached_settings(~D[2024-01-15], settings)
      "January 15, 2024"
  """
  def format_date_with_cached_settings(date, settings) do
    date_format = viewer_date_format(Map.get(settings, "date_format", "Y-m-d"))
    format_date(in_zone(date, Map.get(settings, "time_zone")), date_format)
  end

  @doc """
  Formats a time using pre-loaded time format settings (cache-optimized).
  An instant gives its time in `settings["time_zone"]` when the settings
  carry it.

  ## Examples

      iex> settings = %{"time_format" => "h:i A"}
      iex> PhoenixKit.Utils.Date.format_time_with_cached_settings(~T[15:30:00], settings)
      "3:30 PM"
  """
  def format_time_with_cached_settings(time, settings) do
    time_format = Map.get(settings, "time_format", "H:i")
    format_time(in_zone(time, Map.get(settings, "time_zone")), time_format)
  end

  @doc """
  Formats a datetime with timezone using pre-loaded settings (cache-optimized).

  This function combines timezone conversion with cached date/time formatting
  for optimal performance when processing multiple users' data.

  ## Examples

      iex> settings = %{"date_format" => "F j, Y"}
      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_datetime_with_user_timezone_cached(~N[2024-01-15 15:30:00], user, settings)
      "January 15, 2024"
  """
  def format_datetime_with_user_timezone_cached(datetime, user, settings) do
    date_format = user_date_format(user, Map.get(settings, "date_format", "Y-m-d"))
    format_datetime_with_timezone_cached(datetime, date_format, user, settings)
  end

  @doc """
  Formats a date with timezone using pre-loaded settings (cache-optimized).

  ## Examples

      iex> settings = %{"date_format" => "F j, Y"}
      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_date_with_user_timezone_cached(~D[2024-01-15], user, settings)
      "January 15, 2024"
  """
  def format_date_with_user_timezone_cached(date, user, settings) do
    date_format = user_date_format(user, Map.get(settings, "date_format", "Y-m-d"))
    format_date_with_timezone_cached(date, date_format, user, settings)
  end

  @doc """
  Formats a time with timezone using pre-loaded settings (cache-optimized).

  ## Examples

      iex> settings = %{"time_format" => "h:i A"}
      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.format_time_with_user_timezone_cached(~T[15:30:00], user, settings)
      "8:30 PM"
  """
  def format_time_with_user_timezone_cached(time, user, settings) do
    time_format = Map.get(settings, "time_format", "H:i")
    format_time_with_timezone_cached(time, time_format, user, settings)
  end

  @doc """
  Gets the effective timezone for a user using cached system timezone.

  Optimized version that accepts pre-loaded system timezone setting.

  ## Examples

      iex> settings = %{"time_zone" => "+1"}
      iex> user = %User{user_timezone: nil}
      iex> PhoenixKit.Utils.Date.get_user_timezone_cached(user, settings)
      "+1"

      iex> user = %User{user_timezone: "+5"}
      iex> PhoenixKit.Utils.Date.get_user_timezone_cached(user, %{})
      "+5"
  """
  def get_user_timezone_cached(user, settings) do
    case user.user_timezone do
      value when value in [nil, ""] -> Map.get(settings, "time_zone", "0")
      timezone -> timezone
    end
  end

  # ═══════════════════════════════════════════════════════════════════════════
  # Timezone offset helpers — for converting between UTC and system timezone
  # stored as a numeric hour offset string (e.g., "2", "-5", "5.5").
  # Used primarily for datetime-local form inputs which have no timezone.
  # ═══════════════════════════════════════════════════════════════════════════

  @doc """
  Converts a timezone value to its offset from UTC in seconds, right now.

  Deprecated: every caller that added this to another instant was an hour
  off across a daylight-saving switch (the calendar's day window, the
  bookings frame), because an IANA zone has no single offset. Use
  `PhoenixKit.Utils.TimeZone.shift/2` to display an instant, `from_wall/2`
  to read a typed wall clock, `date_start/2` for a day window and
  `local_date/2` for "today" — each resolves the instant it is given.

  Accepts a legacy offset like `"0"`, `"2"`, `"-5"`, `"5.5"` (hours from
  UTC) or an IANA id (resolved for this instant). Returns `0` for invalid
  input (safe default).

  ## Examples

      iex> PhoenixKit.Utils.Date.offset_to_seconds("0")
      0

      iex> PhoenixKit.Utils.Date.offset_to_seconds("2")
      7200

      iex> PhoenixKit.Utils.Date.offset_to_seconds("-5")
      -18000

      iex> PhoenixKit.Utils.Date.offset_to_seconds("5.5")
      19800

      iex> PhoenixKit.Utils.Date.offset_to_seconds("invalid")
      0
  """
  @deprecated "A snapshot of the offset now; use TimeZone.shift/2, from_wall/2, date_start/2 or local_date/2, which resolve the instant being converted"
  def offset_to_seconds(tz_offset) when is_binary(tz_offset) do
    # Delegated so an IANA identifier resolves instead of falling through to 0.
    # The old body was `Float.parse/1`, which cannot read "Europe/Warsaw" and
    # returned 0 — so every caller silently computed in UTC on any site that
    # used the timezone picker, which since the move to IANA ids is every site
    # that has touched the setting. Callers doing arithmetic across a
    # daylight-saving boundary want `TimeZone.shift/2` or `from_wall/2`, which
    # are correct per-instant; this is a snapshot of the offset now.
    TimeZone.offset_seconds(tz_offset)
  end

  def offset_to_seconds(_), do: 0

  @doc """
  Shifts a DateTime by the system timezone offset (for display purposes only).

  The result is NOT a properly-zoned DateTime — its `time_zone` still says UTC.
  Use only when you need the wall-clock value for display. Never store this.
  """
  def shift_to_offset(%DateTime{} = dt, tz_offset) do
    # Routed through TimeZone so an IANA identifier works here too. The old
    # body added `offset_to_seconds/1`, which cannot parse "Europe/Warsaw" and
    # returned 0 — silently rendering UTC once a site set a named timezone.
    TimeZone.shift(dt, tz_offset)
  end

  @doc """
  `parse_datetime_local/2` in the site time zone (`site_time_zone/0`): what
  `<.datetime_input>` submits (`"YYYY-MM-DDTHH:MM"`, the wall clock in the
  site zone) as the UTC `DateTime` to store.
  """
  @spec parse_datetime_local(String.t() | nil) ::
          {:ok, DateTime.t()} | {:error, :empty | :invalid_format}
  def parse_datetime_local(str), do: parse_datetime_local(str, site_time_zone())

  @doc """
  Parses a datetime-local input value (assumed to be in `tz_offset` timezone)
  and returns the equivalent UTC `DateTime`.

  Returns `{:ok, datetime}` or an error tuple. The tolerance input format is
  `"YYYY-MM-DDTHH:MM"` (no seconds) or `"YYYY-MM-DDTHH:MM:SS"`.

  ## Examples

      iex> {:ok, dt} = PhoenixKit.Utils.Date.parse_datetime_local("2026-04-14T12:00", "0")
      iex> DateTime.to_iso8601(dt)
      "2026-04-14T12:00:00Z"

      iex> {:ok, dt} = PhoenixKit.Utils.Date.parse_datetime_local("2026-04-14T12:00", "2")
      iex> DateTime.to_iso8601(dt)
      "2026-04-14T10:00:00Z"

      iex> PhoenixKit.Utils.Date.parse_datetime_local("not-a-date", "0")
      {:error, :invalid_format}
  """
  def parse_datetime_local("", _tz_offset), do: {:error, :empty}
  def parse_datetime_local(nil, _tz_offset), do: {:error, :empty}

  def parse_datetime_local(str, tz_offset) when is_binary(str) do
    case parse_naive_datetime_local(str) do
      {:ok, naive} ->
        # TimeZone.from_wall/2 rather than subtracting a fixed offset: with a
        # named timezone the offset depends on the date being parsed, so a
        # window scheduled across a daylight-saving boundary lands on the hour
        # the admin actually typed.
        case TimeZone.from_wall(naive, tz_offset) do
          {:ok, utc} -> {:ok, utc}
          :error -> {:error, :invalid_format}
        end

      {:error, _reason} ->
        {:error, :invalid_format}
    end
  end

  defp parse_naive_datetime_local(str) do
    # datetime-local inputs typically return "YYYY-MM-DDTHH:MM" (no seconds)
    case NaiveDateTime.from_iso8601(str <> ":00") do
      {:ok, naive} -> {:ok, naive}
      _ -> NaiveDateTime.from_iso8601(str)
    end
  end

  @doc """
  `format_datetime_local/2` in the site time zone (`site_time_zone/0`): a
  stored UTC `DateTime` as the `"YYYY-MM-DDTHH:MM"` wall clock
  `<.datetime_input>` shows. `""` for `nil`.
  """
  @spec format_datetime_local(DateTime.t() | nil) :: String.t()
  def format_datetime_local(dt), do: format_datetime_local(dt, site_time_zone())

  @doc """
  Formats a UTC `DateTime` as a `datetime-local`-compatible string,
  shifted to the given timezone offset.

  Returns `""` for `nil` input. Output format: `"YYYY-MM-DDTHH:MM"`.

  ## Examples

      iex> PhoenixKit.Utils.Date.format_datetime_local(~U[2026-04-14 12:00:00Z], "0")
      "2026-04-14T12:00"

      iex> PhoenixKit.Utils.Date.format_datetime_local(~U[2026-04-14 12:00:00Z], "2")
      "2026-04-14T14:00"

      iex> PhoenixKit.Utils.Date.format_datetime_local(nil, "0")
      ""
  """
  def format_datetime_local(nil, _tz_offset), do: ""

  def format_datetime_local(%DateTime{} = dt, tz_offset) do
    Calendar.strftime(shift_to_offset(dt, tz_offset), "%Y-%m-%dT%H:%M")
  end
end
