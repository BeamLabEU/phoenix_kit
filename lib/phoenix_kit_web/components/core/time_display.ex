defmodule PhoenixKitWeb.Components.Core.TimeDisplay do
  @moduledoc """
  Provides time and date display components with relative and absolute formatting.

  These components handle time formatting consistently across the application,
  including relative time displays ("5m ago"), age badges with color coding,
  and expiration date formatting.
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext
  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate

  @doc """
  Displays relative time (e.g., "5m ago", "2h ago", "3d ago").

  Rendered by the server in the user's language, with the plural form the
  count needs. The text is what it was at render time; it moves on when the
  page re-renders, not by itself in the browser. The `title` is the moment
  itself in the site time zone (Settings → `time_zone`), as `YYYY-MM-DD HH:MM`.
  A `NaiveDateTime` is read as UTC.

  ## Live updates

  With `live` the text keeps moving in the browser: the `TimeAgo` hook
  rewrites it in the page's language (`Intl.RelativeTimeFormat`: "5 min
  ago", "5 min tagasi", "1 day ago"; from a week back the date), so a list
  left open does not keep saying "just now". The server's text is what shows
  until the hook mounts. A hook needs a DOM `id`, so `live` requires one.
  `locale` overrides the language (default: the current Gettext locale).

  ## Long style

  `style="long"` writes the words out: "5 minutes ago", "1 hour ago",
  "2 days ago" (ru "5 минут назад"), and "just now" under a minute. With
  `live` the hook writes Intl's long form too ("5 minutes ago", "5 minuti
  fa").

  ## Attributes
  - `datetime` - DateTime or NaiveDateTime, or nil
  - `class` - CSS classes (default: "text-xs")
  - `id` - Optional DOM id; required with `live`
  - `live` - Keep the text current in the browser (default: false)
  - `locale` - The language the hook writes in (default: the Gettext locale)
  - `style` - `"short"` ("5m ago", the default) or `"long"` ("5 minutes ago")

  ## Examples

      <.time_ago datetime={session.connected_at} />
      <.time_ago datetime={user.last_seen} class="text-sm text-gray-500" />
      <.time_ago datetime={nil} />  # Shows "—"
      <.time_ago datetime={request.inserted_at} id="request-time-123" />
      <.time_ago datetime={comment.inserted_at} id={"comment-time-\#{comment.uuid}"} live />
      <.time_ago datetime={event.inserted_at} style="long" />
  """
  attr :datetime, :any, required: true
  attr :class, :string, default: "text-xs"
  attr :id, :string, default: nil, doc: "Optional DOM id; required with `live`"

  attr :live, :boolean,
    default: false,
    doc: "Keep the text current in the browser, in the page's language (the TimeAgo hook)"

  attr :locale, :string,
    default: nil,
    doc: "The language the live text is written in; default the current Gettext locale"

  attr :style, :string,
    default: "short",
    values: ~w(short long),
    doc: ~s|How the text reads: "short" ("5m ago") or "long" ("5 minutes ago")|

  def time_ago(assigns) do
    if assigns.live and assigns.id in [nil, ""] do
      raise ArgumentError,
            "<.time_ago live> needs an id: a LiveView hook cannot mount without one"
    end

    locale =
      case assigns.locale do
        value when is_binary(value) and value != "" -> value
        _ -> Gettext.get_locale(PhoenixKitWeb.Gettext)
      end

    assigns =
      assigns
      |> assign(:iso_datetime, format_iso8601(assigns.datetime))
      |> assign(:hook_locale, assigns.live && hook_locale(locale))

    ~H"""
    <%= if @iso_datetime do %>
      <time
        id={@id}
        class={@class}
        datetime={@iso_datetime}
        title={format_datetime_title(@datetime)}
        phx-hook={@live && "TimeAgo"}
        data-datetime={@live && @iso_datetime}
        data-locale={@hook_locale}
        data-style={@live && @style == "long" && "long"}
      >
        {format_time_ago(@datetime, @style)}
      </time>
    <% else %>
      <span class={@class}>—</span>
    <% end %>
    """
  end

  # Gettext may name a locale `pt_BR`; Intl throws on the underscore and the
  # hook would write English.
  defp hook_locale(locale), do: String.replace(locale, "_", "-")

  @doc """
  Displays expiration date with formatting.

  ## Attributes
  - `date` - DateTime or nil
  - `class` - CSS classes

  ## Examples

      <.expiration_date date={code.expiration_date} />
      <.expiration_date date={nil} />  # Shows "No expiration"
  """
  attr :date, :any, default: nil
  attr :class, :string, default: "text-sm"

  def expiration_date(assigns) do
    ~H"""
    <span class={@class}>
      {format_expiration(@date)}
    </span>
    """
  end

  @doc """
  Displays age badge with color coding based on age in days.

  Color coding:
  - Green (success): Today (< 1 day)
  - Blue (info): Recent (< 7 days)
  - Yellow (warning): Week+ (< 30 days)
  - Red (error): Month+ (>= 30 days)

  ## Attributes
  - `days` - Number of days (integer)
  - `class` - Additional CSS classes

  ## Examples

      <.age_badge days={session.age_in_days} />
      <.age_badge days={0} />  # Shows "Today" in green
      <.age_badge days={45} class="ml-2" />  # Shows "45d" in red
  """
  attr :days, :integer, required: true
  attr :class, :string, default: ""

  def age_badge(assigns) do
    assigns = assign(assigns, :badge_data, format_age(assigns.days))

    ~H"""
    <% {badge_class, badge_text} = @badge_data %>
    <span class={["badge", badge_class, @class]}>
      {badge_text}
    </span>
    """
  end

  @doc """
  Displays formatted duration between two DateTime values.

  Formats duration in human-readable format with appropriate units:
  - Less than 1 minute: "45s"
  - Less than 1 hour: "5m 30s"
  - 1 hour or more: "2h 15m"

  ## Attributes
  - `start_time` - Start DateTime
  - `end_time` - End DateTime
  - `class` - CSS classes

  ## Examples

      <.duration_display start_time={@log.queued_at} end_time={@log.sent_at} />
      <%!-- Shows: "3m 45s" --%>

      <.duration_display
        start_time={@log.sent_at}
        end_time={@log.delivered_at}
        class="text-sm font-mono"
      />
      <%!-- Shows: "125s" --%>
  """
  attr :start_time, :any, required: true
  attr :end_time, :any, required: true
  attr :class, :string, default: ""

  def duration_display(assigns) do
    ~H"""
    <span class={@class}>
      {format_duration(@start_time, @end_time)}
    </span>
    """
  end

  # Private formatters

  defp format_iso8601(nil), do: nil

  defp format_iso8601(datetime) when is_struct(datetime, DateTime) do
    DateTime.to_iso8601(datetime)
  end

  defp format_iso8601(datetime) when is_struct(datetime, NaiveDateTime) do
    NaiveDateTime.to_iso8601(datetime) <> "Z"
  end

  defp format_iso8601(_), do: nil

  defp format_time_ago(nil, _style), do: "—"

  defp format_time_ago(datetime, style) when is_struct(datetime, DateTime) do
    now = UtilsDate.utc_now()
    diff_seconds = DateTime.diff(now, datetime, :second)
    format_seconds_ago(diff_seconds, style)
  end

  defp format_time_ago(datetime, style) when is_struct(datetime, NaiveDateTime) do
    now = NaiveDateTime.utc_now()
    diff_seconds = NaiveDateTime.diff(now, datetime, :second)
    format_seconds_ago(diff_seconds, style)
  end

  defp format_time_ago(_, _style), do: gettext("Unknown")

  # A moment ahead of the clock (skew, a scheduled time) reads as 0s ago:
  # a plural form needs a count of zero or more.
  defp format_seconds_ago(diff_seconds, style) when diff_seconds < 0,
    do: format_seconds_ago(0, style)

  defp format_seconds_ago(diff_seconds, "long") do
    cond do
      diff_seconds < 60 ->
        gettext("just now")

      diff_seconds < 3_600 ->
        ngettext("%{count} minute ago", "%{count} minutes ago", div(diff_seconds, 60))

      diff_seconds < 86_400 ->
        ngettext("%{count} hour ago", "%{count} hours ago", div(diff_seconds, 3_600))

      true ->
        ngettext("%{count} day ago", "%{count} days ago", div(diff_seconds, 86_400))
    end
  end

  defp format_seconds_ago(diff_seconds, _style) do
    cond do
      diff_seconds < 60 ->
        ngettext("%{count}s ago", "%{count}s ago", diff_seconds)

      diff_seconds < 3_600 ->
        ngettext("%{count}m ago", "%{count}m ago", div(diff_seconds, 60))

      diff_seconds < 86_400 ->
        ngettext("%{count}h ago", "%{count}h ago", div(diff_seconds, 3_600))

      true ->
        ngettext("%{count}d ago", "%{count}d ago", div(diff_seconds, 86_400))
    end
  end

  # Digits only, so it reads the same in every language; the moment is shown
  # in the site time zone, the zone read through the settings cache since a
  # list renders one of these per row.
  defp format_datetime_title(datetime)
       when is_struct(datetime, DateTime) or is_struct(datetime, NaiveDateTime) do
    settings = %{
      "date_format" => "Y-m-d",
      "time_format" => "H:i",
      "time_zone" => Settings.get_setting_cached("time_zone", "0")
    }

    UtilsDate.format_datetime_with_cached_settings(datetime, settings) <>
      " " <> UtilsDate.format_time_with_cached_settings(datetime, settings)
  end

  defp format_datetime_title(_), do: nil

  defp format_expiration(nil), do: gettext("No expiration")

  defp format_expiration(date) do
    UtilsDate.short_with_year(date)
  end

  defp format_age(days) when days < 1, do: {"badge-success", gettext("Today")}
  defp format_age(days) when days < 7, do: {"badge-info", "#{days}d"}
  defp format_age(days) when days < 30, do: {"badge-warning", "#{days}d"}
  defp format_age(days), do: {"badge-error", "#{days}d"}

  defp format_duration(start_time, end_time)
       when is_struct(start_time, DateTime) and is_struct(end_time, DateTime) do
    diff_seconds = DateTime.diff(end_time, start_time, :second)

    cond do
      diff_seconds < 60 -> "#{diff_seconds}s"
      diff_seconds < 3600 -> "#{div(diff_seconds, 60)}m #{rem(diff_seconds, 60)}s"
      true -> "#{div(diff_seconds, 3600)}h #{div(rem(diff_seconds, 3600), 60)}m"
    end
  end

  defp format_duration(_, _), do: "—"
end
