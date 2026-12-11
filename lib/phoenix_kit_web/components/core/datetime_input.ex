defmodule PhoenixKitWeb.Components.Core.DatetimeInput do
  @moduledoc """
  A date-and-time field (`<.datetime_input>`) and a time-of-day field
  (`<.time_input>`) that edit a **wall-clock time in the site's time zone**
  (Settings → `time_zone`), shown and typed in the site's `date_format` and
  `time_format`, with a quiet notice under the field when the browser's zone
  is not the site's.

  Why not `<input type="datetime-local">` / `<input type="time">`: the browser
  draws them, so an iPad shows AM/PM on a 24-hour site and the date in the
  device's order, and nothing says *which* zone the time is in. A person in
  New York editing a Tallinn site's 19:00 needs to know that it is 12:00 for
  them.

  ## Usage

      <.datetime_input field={@form[:starts_at]} label="Starts" />
      <.datetime_input field={@form[:due_at]} label="Due" default_time="17:00" zone_label />
      <.datetime_input name="filter[from]" id="from" value={@from} bare size="sm" label="From" />
      <.time_input field={@form[:opens_at]} label="Opens" />
      <.time_input name="slot" id="slot" value={~T[09:30:00]} notice={false} />

  ## The value

  The field edits the wall clock **in `zone`** (default: the site time zone,
  `PhoenixKit.Utils.Date.site_time_zone/0`, an IANA id or a legacy offset
  such as `"0"`, `"2"`, `"-5"`, `"5.5"`). What the form submits is what a
  browser's own input submits, so receivers keep their parsing:

    * `datetime_input` — `"YYYY-MM-DDTHH:MM"` (as `datetime-local`), `""`
      when the date is empty.
    * `time_input` — `"HH:MM"` (as `type="time"`), `""` when empty.

  To store an instant, convert the submitted wall clock to UTC **before**
  casting it into a `:utc_datetime` field (Ecto would otherwise read
  `"2026-12-12T19:00"` as 19:00 UTC):

      {:ok, utc} = PhoenixKit.Utils.Date.parse_datetime_local(params["starts_at"])
      # another zone: parse_datetime_local(value, zone) / TimeZone.from_wall/2

  and back for display, which the component does itself for a `%DateTime{}`
  value: `PhoenixKit.Utils.Date.format_datetime_local/1`.

  Values the component takes: a `%DateTime{}` (shifted into `zone`), a
  `%NaiveDateTime{}` or an ISO string (taken as the wall clock, as posted), a
  `%Date{}` (midnight), for `time_input` a `%Time{}` or `"HH:MM"`. A string
  that is not one (a changeset echoing bad input) is shown as given and the
  hook marks it, so the person corrects it.

  ## Markup and progressive enhancement

      <div id="x-dt" phx-hook="PkDateTimeInput" data-…>
        <input type="datetime-local" id="x-datetime" name="…">  <%!-- the value --%>
        <.date_input id="x" bare …/>                             <%!-- no name --%>
        <input type="text" id="x-time" data-dt-time>             <%!-- no name --%>
        <span id="x-time-hint" role="status">                    <%!-- a rejected entry --%>
        <p id="x-zone" data-dt-notice>                           <%!-- the zone notice --%>
      </div>

  The server renders a plain native `datetime-local` (or `time`) input with
  the caller's `name` and the value, and the site-format parts `hidden`: a
  page where no hook runs (a controller template) submits a working value.
  The hook sets `data-enhanced` (Tailwind `group-data-[enhanced]/pk-dt:`
  classes) and the parts take over; the native input stays in the form,
  invisible, as the value element, so LiveViewTest's `form/3` and every
  receiver keep working. A host stylesheet without those utilities keeps
  the native input (the hook notices and warns once in the console).

  For `datetime_input` the date part is a `<.date_input>` (site date
  format, calendar, the same commit rules) with the caller's `id`, so
  `<label for>` points at it; the time text is `<id>-time`, the value element
  `<id>-datetime`. For `time_input` the time text carries the `id` and the
  value element is `<id>-value`.

  ## The commit contract (hook `PkDateTimeInput`)

  The parts never talk to LiveView: their events stop at the field. The
  date commits like `date_input` (blur, Enter, a day picked in the
  calendar, ✕); the time commits on blur, Enter, or a time picked from the
  list. A commit reads the time (`17:30`, `17.30`, `1730`, `930`, `17`,
  `5:30 pm`, `5pm`, `5:30 p.m.`; seconds are dropped), writes it back in
  the site format and, when the composed value changed, sets the value
  element and fires `input` on it, so the form's `phx-change` runs at once
  with `_target` = the caller's `name` (a caller can relabel its button
  live: "Publish now" → "Schedule for 19 Dec, 08:18"). A date with an
  empty time takes `default_time` (`"HH:MM"`, or `"now"`: the current
  time in `zone`).
  Text that is not a time, or a value outside `min`/`max`, leaves the value
  unchanged and marks the time field (`input-error`, `aria-invalid`,
  `setCustomValidity`, the message in a `role="status"` hint). `required`
  stays on the value element (focus sent there goes to the visible part).

  ## Picking

  Each picker closes once it has its answer, and only it:

    * The calendar (`date_input`'s) closes on a day. When the time is still
      empty the list of times opens next, so a day and a time are two
      clicks.
    * The list of times (the clock button, or Alt+↓ in the time) lists
      every `time_step` minutes (default 30) in the site format, scrolled to
      the time shown, or now. A pick commits and closes it; ↑/↓/Home/End
      move; Escape closes only the list (the keydown stops at the field, so
      a surrounding `<.modal>`/PkDialog stays open); a press outside it, a
      resize or the owning `<dialog>` closing closes it. `suggestions={false}`
      leaves it out.
    * On a phone the calendar is the browser's own date picker
      (`date_input`'s rule); the list of times is the same.

  ## The empty state

  `empty_text` is what the empty field shows (`"Now"`, `"Not scheduled"`),
  for a field whose emptiness means something; with `live_clock` the time
  part shows the current time in `zone`, moved on every minute ("Now" in
  the date, `08:18` in the time; `Now · 08:18` in a `time_input`), so a
  caller needs no "leave empty to publish now" hint. Clearing the date (✕,
  or emptying it) empties the time too and the field is back in that state.

  ## The zone notice

  With `notice` (default true) the hook compares the site zone's offset with
  the browser's (`Intl`) **at the entered instant**, so a daylight-saving
  difference is judged on the day being edited, and shows under the field:

      Site time (Europe/Tallinn). Your time: Thu, Dec 12, 12:00 PM (America/New York).

  It follows the value as it changes (the time while it is typed), says
  "Site time (…). You are in …." while the field is empty, and shows
  nothing when the offsets agree or the browser cannot say its zone. The
  local time is written by `Intl` in the UI language, on the site's 12/24-hour
  clock. A wall time that does not exist in the site zone (the hour skipped
  in spring) is read as the instant the clocks jump to and one that happens
  twice as the first, as `PhoenixKit.Utils.TimeZone.from_wall/2` does.
  `zone_label` puts the zone's name after the label for a field where it
  should always be visible. Pass `zone` to edit in another zone (a person's
  own, `TimeZone.for_viewer/1`); the notice then reads "Time in …".

  `time_input` has no date: its notice reads the time on `date` (default:
  today in `zone`).
  """

  use Phoenix.Component
  use Gettext, backend: PhoenixKitWeb.Gettext

  import PhoenixKitWeb.Components.Core.FormFieldError, only: [error: 1]
  import PhoenixKitWeb.Components.Core.Input, only: [field_errors: 1]
  import PhoenixKitWeb.Components.Core.DateInput, only: [date_input: 1]
  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.Settings
  alias PhoenixKit.Utils.Date, as: UtilsDate
  alias PhoenixKit.Utils.TimeZone
  alias PhoenixKitWeb.Components.Core.DateInput

  @time_formats ["H:i", "h:i A"]

  # What the value element takes from `rest` (it is the submitted control);
  # `data-*` by prefix. `phx-target`/`phx-value-*` go to every element.
  @value_rest [:form, :"phx-change"]

  # Meaningless for these fields, or dropped on purpose (`phx-debounce`:
  # commits are discrete).
  @dropped_rest [
    :"phx-debounce",
    :pattern,
    :maxlength,
    :minlength,
    :size,
    :accept,
    :capture,
    :multiple,
    :step,
    :list,
    :cols,
    :rows
  ]

  @value_enhanced [
    "group-data-[enhanced]/pk-dt:absolute",
    "group-data-[enhanced]/pk-dt:inset-0",
    "group-data-[enhanced]/pk-dt:h-full",
    "group-data-[enhanced]/pk-dt:w-full",
    "group-data-[enhanced]/pk-dt:opacity-0",
    "group-data-[enhanced]/pk-dt:pointer-events-none"
  ]

  @doc """
  A date and a time of day, in the site's formats and time zone. See the
  moduledoc for the value, the commit contract and the zone notice.
  """
  attr :id, :any, default: nil
  attr :name, :any, default: nil
  attr :label, :string, default: nil

  attr :value, :any,
    default: nil,
    doc:
      "a `DateTime` (shown in `zone`), a `NaiveDateTime`/ISO string (the wall clock), a `Date` or nil"

  attr :field, Phoenix.HTML.FormField, doc: "a form field, e.g. `@form[:starts_at]`"
  attr :errors, :list, default: []
  attr :class, :any, default: nil, doc: "extra classes on the visible inputs"
  attr :wrapper_class, :any, default: nil, doc: "extra classes for the outer wrapper"
  attr :size, :string, default: "md", values: ~w(xs sm md)
  attr :bare, :boolean, default: false, doc: "the control alone (no label, wrapper or errors)"
  attr :min, :any, default: nil, doc: "earliest value: like `value`"
  attr :max, :any, default: nil, doc: "latest value: like `value`"

  attr :default_time, :string,
    default: "00:00",
    doc: "`HH:MM` a date with no time takes, or `\"now\"` (the current time in `zone`)"

  attr :zone, :string,
    default: nil,
    doc: "the zone the field edits in (IANA id or legacy offset); default: the site's"

  attr :notice, :boolean, default: true, doc: "the browser-zone notice under the field"

  attr :zone_label, :any,
    default: false,
    doc: "`true` puts the zone's name after the label; a string puts that text"

  attr :suggestions, :boolean,
    default: true,
    doc: "a clock button with a list of times every `time_step` minutes"

  attr :time_step, :integer, default: 30, doc: "minutes between the listed times"

  attr :empty_text, :string,
    default: nil,
    doc: "shown in the empty field (e.g. \"Now\"), for a field whose emptiness means something"

  attr :live_clock, :boolean,
    default: false,
    doc: "while empty, the time part shows the current time in `zone`, ticking"

  attr :format, :string, default: nil, doc: "date format; default: Settings `date_format`"
  attr :time_format, :string, default: nil, doc: "`H:i` or `h:i A`; default: Settings"
  attr :locale, :string, default: nil, doc: "BCP 47 tag; default: the UI language"
  attr :today, :any, default: nil, doc: "a `Date`; default: today in `zone`"
  attr :html, :map, default: %{}, doc: "extra HTML attributes as a map, merged into `rest`"

  attr :rest, :global,
    include: ~w(autofocus autocomplete disabled form readonly required step list style title)

  def datetime_input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, field_errors(field))
    |> assign(:name, assigns.name || field.name)
    |> assign(:value, if(assigns.value == nil, do: field.value, else: assigns.value))
    |> datetime_input()
  end

  def datetime_input(assigns) do
    zone = assigns.zone || UtilsDate.site_time_zone()
    time_format = normalize_time_format(assigns.time_format)
    date_format = assigns.format || site_date_format()
    parts = split_datetime(assigns.value, zone)
    min = split_datetime(assigns.min, zone)
    max = split_datetime(assigns.max, zone)
    fmt = &format_wall(&1, date_format, time_format)

    assigns
    |> common(:datetime, zone, time_format, parts)
    |> assign(:date, parts.date)
    |> assign(:date_format, date_format)
    |> assign(:min_iso, valid_iso(min))
    |> assign(:max_iso, valid_iso(max))
    |> assign(:min_date, valid_iso(min) && min.date)
    |> assign(:max_date, valid_iso(max) && max.date)
    |> assign(:today, assigns.today || TimeZone.local_date(DateTime.utc_now(), zone))
    |> assign(:anchor, nil)
    |> assign(
      :range_message,
      range_message(valid_naive(min), valid_naive(max), fmt)
    )
    |> render_datetime()
  end

  @doc """
  A time of day alone, in the site's time format. Submits `"HH:MM"` (or
  `""`). The zone notice reads the time on `date` (default: today in `zone`).
  """
  attr :id, :any, default: nil
  attr :name, :any, default: nil
  attr :label, :string, default: nil
  attr :value, :any, default: nil, doc: "a `Time`, `\"HH:MM\"`, a `DateTime` (its time in `zone`)"
  attr :field, Phoenix.HTML.FormField, doc: "a form field, e.g. `@form[:opens_at]`"
  attr :errors, :list, default: []
  attr :class, :any, default: nil
  attr :wrapper_class, :any, default: nil
  attr :size, :string, default: "md", values: ~w(xs sm md)
  attr :bare, :boolean, default: false
  attr :min, :any, default: nil, doc: "a `Time` or `\"HH:MM\"`"
  attr :max, :any, default: nil, doc: "a `Time` or `\"HH:MM\"`"
  attr :date, :any, default: nil, doc: "the day the notice reads the time on; default: today"
  attr :zone, :string, default: nil
  attr :notice, :boolean, default: true
  attr :zone_label, :any, default: false

  attr :suggestions, :boolean,
    default: true,
    doc: "a clock button with a list of times every `time_step` minutes"

  attr :time_step, :integer, default: 30, doc: "minutes between the listed times"

  attr :empty_text, :string,
    default: nil,
    doc: "shown in the empty field (e.g. \"Now\"), for a field whose emptiness means something"

  attr :live_clock, :boolean,
    default: false,
    doc: "while empty, the time part shows the current time in `zone`, ticking"

  attr :time_format, :string, default: nil
  attr :locale, :string, default: nil
  attr :html, :map, default: %{}

  attr :rest, :global,
    include: ~w(autofocus autocomplete disabled form readonly required step list style title)

  def time_input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, field_errors(field))
    |> assign(:name, assigns.name || field.name)
    |> assign(:value, if(assigns.value == nil, do: field.value, else: assigns.value))
    |> time_input()
  end

  def time_input(assigns) do
    zone = assigns.zone || UtilsDate.site_time_zone()
    time_format = normalize_time_format(assigns.time_format)
    parts = split_time(assigns.value, zone)
    min = split_time(assigns.min, zone).time
    max = split_time(assigns.max, zone).time

    anchor =
      case assigns.date do
        %Date{} = date -> date
        _ -> TimeZone.local_date(DateTime.utc_now(), zone)
      end

    fmt = &format_clock(&1, time_format)

    assigns
    |> common(:time, zone, time_format, parts)
    |> assign(:min_iso, min)
    |> assign(:max_iso, max)
    |> assign(:anchor, Date.to_iso8601(anchor))
    |> assign(:default_time, nil)
    |> assign(
      date: nil,
      date_format: nil,
      today: nil,
      min_date: nil,
      max_date: nil,
      date_html: %{}
    )
    |> assign(:range_message, range_message(min, max, fmt))
    |> render_field()
  end

  # What both components assign: ids, the split `rest`, the time text, the
  # notice's data.
  defp common(assigns, kind, zone, time_format, parts) do
    id = assigns.id || derive_id(assigns.name)
    rest = assigns.rest |> Map.merge(assigns.html) |> Map.drop(@dropped_rest)
    {value_rest, text_rest} = split_rest(rest)
    field_name = text_rest[:"aria-label"] || blank_to_nil(assigns.label)
    given_describedby = text_rest[:"aria-describedby"]
    text_rest = Map.drop(text_rest, [:"aria-label", :"aria-describedby"])
    # In datetime_input the date part takes the focus first.
    text_rest = if kind == :datetime, do: Map.delete(text_rest, :autofocus), else: text_rest

    # In datetime_input the caller's id is the date text's, so `<label for>`
    # reaches it; in time_input it is the time text's.
    time_id = if kind == :datetime, do: "#{id}-time", else: id
    notice_id = "#{id}-zone"
    hint_id = "#{time_id}-hint"

    time_label =
      case {kind, field_name} do
        {:datetime, nil} -> gettext("Time")
        {:datetime, name} -> gettext("Time for %{name}", name: name)
        {:time, name} -> name
      end

    assigns
    |> assign(:id, id)
    |> assign(:kind, kind)
    |> assign(:time_id, time_id)
    |> assign(:hint_id, hint_id)
    |> assign(:notice_id, notice_id)
    |> assign(:iso, parts.iso)
    |> assign(:time_text, parts.typed || (parts.time && format_clock(parts.time, time_format)))
    |> assign(:time_format, time_format)
    |> assign(:placeholder, placeholder(kind, assigns, zone, time_format))
    |> assign(
      :expected,
      gettext("Expected a time like %{example}", example: format_clock("17:30", time_format))
    )
    |> assign(:suggestion_list, suggestions(assigns, time_format))
    |> assign(:value_rest, value_rest)
    |> assign(:text_rest, text_rest)
    |> assign(:field_name, field_name)
    |> assign(:time_label, time_label)
    |> assign(
      :describedby,
      describedby(given_describedby, [hint_id | if(assigns.notice, do: [notice_id], else: [])])
    )
    |> assign(:disabled?, truthy?(rest[:disabled]))
    |> assign(:readonly?, truthy?(rest[:readonly]))
    |> assign(:required?, truthy?(rest[:required]))
    |> assign(:zone_attrs, zone_attrs(zone))
    |> assign(:zone_suffix, zone_suffix(assigns.zone_label, zone))
    |> assign(:notice_texts, notice_texts(assigns.zone, zone))
    |> assign(:locale_tag, locale_tag(assigns.locale))
    |> assign(:value_enhanced, @value_enhanced)
  end

  defp render_datetime(assigns) do
    assigns =
      assign(
        assigns,
        :date_html,
        assigns.rest
        |> Map.merge(assigns.html)
        |> Map.take([:form, :autofocus, :"phx-target"])
        |> Map.merge(Map.filter(assigns.text_rest, fn {k, _} -> phx_value?(k) end))
        |> then(&if(assigns.disabled?, do: Map.put(&1, :disabled, true), else: &1))
        |> then(&if(assigns.readonly?, do: Map.put(&1, :readonly, true), else: &1))
        |> Map.put(:"aria-describedby", if(assigns.notice, do: assigns.notice_id))
        |> Map.put(:"aria-label", assigns.field_name || gettext("Date"))
      )

    render_field(assigns)
  end

  defp render_field(assigns) do
    ~H"""
    <div :if={!@bare} phx-feedback-for={@name} class={@wrapper_class}>
      <.field_label {assigns} />
      <.dt_control {assigns} />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    <.dt_control :if={@bare} {assigns} />
    """
  end

  defp field_label(assigns) do
    ~H"""
    <label :if={@label && @label != ""} class="label mb-2" for={@id}>
      <span class="font-semibold">{@label}</span>
      <span :if={@zone_suffix} class="text-base-content/60">({@zone_suffix})</span>
      <span :if={@required?} class="text-error ml-0.5" aria-hidden="true">*</span>
    </label>
    """
  end

  # The hook element. As rendered it is a plain native input (named, with
  # the value) and the site-format parts are `hidden`; the hook's
  # `data-enhanced` swaps them.
  defp dt_control(assigns) do
    ~H"""
    <div
      id={"#{@id}-dt"}
      phx-hook="PkDateTimeInput"
      data-kind={@kind}
      data-time-format={@time_format}
      data-default-time={@kind == :datetime && @default_time}
      data-live-clock={@live_clock && "true"}
      data-empty-text={@kind == :time && @empty_text}
      data-date={@kind == :time && @anchor}
      data-min={@min_iso}
      data-max={@max_iso}
      data-expected={@expected}
      data-range-message={@range_message}
      data-locale={@locale_tag}
      data-notice={@notice && "true"}
      data-notice-prefix={@notice_texts.prefix}
      data-notice-value={@notice_texts.value}
      data-notice-empty={@notice_texts.empty}
      {@zone_attrs}
      class={["group/pk-dt", @bare && "inline-block", @bare && @wrapper_class]}
    >
      <div class="relative">
        <input
          type={if @kind == :datetime, do: "datetime-local", else: "time"}
          id={if @kind == :datetime, do: "#{@id}-datetime", else: "#{@id}-value"}
          name={@name}
          value={@iso}
          min={@min_iso}
          max={@max_iso}
          required={@required?}
          readonly={@readonly?}
          disabled={@disabled?}
          aria-label={@field_name}
          data-dt-value
          class={[
            "input transition-colors focus:input-primary",
            !@bare && "w-full",
            size_class(@size),
            @errors != [] && "input-error",
            @class,
            @value_enhanced
          ]}
          {@value_rest}
        />
        <div
          data-dt-parts
          class="hidden flex-wrap items-start gap-1.5 group-data-[enhanced]/pk-dt:flex"
        >
          <.date_input
            :if={@kind == :datetime}
            id={@id}
            value={@date}
            format={@date_format}
            locale={@locale}
            today={@today}
            min={@min_date}
            max={@max_date}
            size={@size}
            errors={@errors}
            class={@class}
            bare
            placeholder={@empty_text}
            html={@date_html}
          />
          <div class="relative">
            <input
              type="text"
              id={@time_id}
              value={@time_text}
              placeholder={@placeholder}
              autocomplete="off"
              aria-label={@time_label}
              aria-describedby={@describedby}
              aria-invalid={@errors != [] && "true"}
              data-has-errors={@errors != [] && "true"}
              readonly={@readonly?}
              disabled={@disabled?}
              data-dt-time
              class={[
                "input transition-colors focus:input-primary w-32",
                @suggestion_list != [] && "pr-9",
                size_class(@size),
                @errors != [] && "input-error",
                @class
              ]}
              {@text_rest}
            />
            <div
              :if={@suggestion_list != [] and !@disabled? and !@readonly?}
              class="absolute inset-y-0 right-1 flex items-center"
            >
              <button
                type="button"
                tabindex="0"
                data-dt-open
                aria-haspopup="listbox"
                aria-expanded="false"
                aria-controls={"#{@time_id}-times"}
                aria-label={gettext("Choose a time")}
                class="btn btn-ghost btn-circle btn-xs"
              >
                <.icon name="hero-clock" class="size-4" />
              </button>
            </div>
            <%!-- The list of times: the clock button (or Alt+↓) opens it, a
                 pick commits and closes it, Escape and a press outside close
                 only it. `phx-update="ignore"`: the hook places it. --%>
            <div
              :if={@suggestion_list != [] and !@disabled? and !@readonly?}
              id={"#{@time_id}-times"}
              popover="manual"
              role="listbox"
              aria-label={@time_label || gettext("Time")}
              phx-update="ignore"
              data-dt-list
              class="inset-auto m-0 max-h-64 w-36 overflow-y-auto rounded-box border border-base-300 bg-base-100 p-1 text-base-content shadow-lg"
            >
              <button
                :for={{hhmm, shown} <- @suggestion_list}
                type="button"
                role="option"
                tabindex="-1"
                data-dt-option={hhmm}
                class="btn btn-ghost btn-sm w-full justify-start font-normal"
              >
                {shown}
              </button>
            </div>
          </div>
        </div>
      </div>
      <%!-- Hook-owned (`phx-update="ignore"`): the rejection message and the
           zone notice. Empty, they take no room. --%>
      <span
        id={@hint_id}
        role="status"
        phx-update="ignore"
        data-dt-hint
        class="mt-1 block text-xs text-error empty:hidden"
      ></span>
      <p
        :if={@notice}
        id={@notice_id}
        phx-update="ignore"
        data-dt-notice
        class="mt-1 text-xs text-base-content/60 empty:hidden"
      >
      </p>
    </div>
    """
  end

  # ── Values ──────────────────────────────────────────────────────────

  @doc false
  # `%{iso, date, time, typed}` of a datetime value: `iso` the value
  # element's value, `date` what the date part shows, `time` `"HH:MM"` or nil,
  # `typed` time text that did not read (kept for the person to correct).
  def split_datetime(value, _zone) when value in [nil, ""], do: empty_datetime()

  def split_datetime(%DateTime{} = dt, zone) do
    dt |> TimeZone.shift(zone) |> DateTime.to_naive() |> split_datetime(zone)
  end

  def split_datetime(%NaiveDateTime{} = n, _zone) do
    date = n |> NaiveDateTime.to_date() |> Date.to_iso8601()
    time = clock(n.hour, n.minute)
    %{iso: date <> "T" <> time, date: date, time: time, typed: nil}
  end

  def split_datetime(%Date{} = date, zone),
    do: split_datetime(NaiveDateTime.new!(date, ~T[00:00:00]), zone)

  def split_datetime(text, zone) when is_binary(text) do
    text = String.trim(text)

    with :error <- parse_instant(text, zone),
         :error <- parse_naive(text) do
      split_text(text, Regex.run(~r/^(\d{4}-\d{2}-\d{2})(?:[T ](.*))?$/, text))
    end
  end

  def split_datetime(_value, _zone), do: empty_datetime()

  defp empty_datetime, do: %{iso: "", date: "", time: nil, typed: nil}

  # Text that is no datetime: a valid day with a time that did not read keeps
  # both (the day in the date part, the text in the time); anything else is
  # echoed in the date part, which marks it.
  defp split_text(text, [_, day | rest]) do
    case {Date.from_iso8601(day), rest |> List.first() |> blank_to_nil()} do
      {{:ok, _}, nil} -> %{iso: day <> "T00:00", date: day, time: "00:00", typed: nil}
      {{:ok, _}, typed} -> %{iso: text, date: day, time: nil, typed: typed}
      _ -> %{iso: text, date: text, time: nil, typed: nil}
    end
  end

  defp split_text(text, _no_match), do: %{iso: text, date: text, time: nil, typed: nil}

  defp parse_instant(text, zone) do
    case DateTime.from_iso8601(text) do
      {:ok, dt, _offset} -> split_datetime(dt, zone)
      _ -> :error
    end
  end

  defp parse_naive(text) do
    case NaiveDateTime.from_iso8601(pad_seconds(text)) do
      {:ok, n} -> split_datetime(n, nil)
      _ -> :error
    end
  end

  @doc false
  # `%{iso, time, typed}` of a time-of-day value.
  def split_time(value, _zone) when value in [nil, ""], do: %{iso: "", time: nil, typed: nil}
  def split_time(%Time{hour: h, minute: m}, _zone), do: time_parts(clock(h, m))

  def split_time(%DateTime{} = dt, zone) do
    dt |> TimeZone.shift(zone) |> DateTime.to_time() |> split_time(zone)
  end

  def split_time(%NaiveDateTime{} = n, zone), do: split_time(NaiveDateTime.to_time(n), zone)

  def split_time(text, zone) when is_binary(text) do
    text = String.trim(text)

    case Time.from_iso8601(pad_seconds(text)) do
      {:ok, time} -> split_time(time, zone)
      _ -> %{iso: text, time: nil, typed: text}
    end
  end

  def split_time(_value, _zone), do: %{iso: "", time: nil, typed: nil}

  defp time_parts(hhmm), do: %{iso: hhmm, time: hhmm, typed: nil}

  defp valid_iso(%{iso: iso, time: time, typed: nil}) when is_binary(time) and iso != "",
    do: iso

  defp valid_iso(_), do: nil

  defp valid_naive(parts) do
    case valid_iso(parts) do
      nil -> nil
      iso -> NaiveDateTime.from_iso8601!(iso <> ":00")
    end
  end

  # `"…THH:MM"` / `"HH:MM"` → with seconds, as ISO 8601 parsing wants.
  defp pad_seconds(text) do
    if Regex.match?(~r/(^|[T ])\d{2}:\d{2}$/, text), do: text <> ":00", else: text
  end

  defp clock(h, m), do: pad2(h) <> ":" <> pad2(m)
  defp pad2(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  # ── Formats ─────────────────────────────────────────────────────────

  @doc false
  def normalize_time_format(format) when format in @time_formats, do: format

  def normalize_time_format(nil) do
    Settings.get_setting_cached("time_format", "H:i") |> normalize_time_format_value()
  end

  def normalize_time_format(_), do: "H:i"

  defp normalize_time_format_value(format) when format in @time_formats, do: format
  defp normalize_time_format_value(_), do: "H:i"

  defp site_date_format, do: DateInput.site_format()

  @doc false
  # `"HH:MM"` (or a `Time`) as the site shows it: `UtilsDate.format_time/2`,
  # which the hook mirrors.
  def format_clock(%Time{} = time, format), do: UtilsDate.format_time(time, format)

  def format_clock(hhmm, format) when is_binary(hhmm),
    do: format_clock(Time.from_iso8601!(hhmm <> ":00"), format)

  defp format_wall(%NaiveDateTime{} = n, date_format, time_format) do
    UtilsDate.format_date(NaiveDateTime.to_date(n), date_format) <>
      " " <> format_clock(NaiveDateTime.to_time(n), time_format)
  end

  # `{"HH:MM", shown}` every `time_step` minutes (1..720), or none.
  defp suggestions(%{suggestions: false}, _format), do: []

  defp suggestions(assigns, format) do
    step = assigns.time_step |> max(1) |> min(720)

    for minute <- 0..(24 * 60 - 1)//step do
      hhmm = clock(div(minute, 60), rem(minute, 60))
      {hhmm, format_clock(hhmm, format)}
    end
  end

  # The time text's placeholder: the time now (`live_clock`, the hook keeps it
  # ticking), after `empty_text` in a time_input; blank next to a date part
  # that says `empty_text`; else an example.
  defp placeholder(kind, assigns, zone, format) do
    now =
      if assigns.live_clock do
        DateTime.utc_now() |> TimeZone.shift(zone) |> DateTime.to_time() |> format_clock(format)
      end

    case {kind, assigns.empty_text, now} do
      {:time, text, now} when is_binary(text) and is_binary(now) -> text <> " · " <> now
      {:time, text, nil} when is_binary(text) -> text
      {_, _, now} when is_binary(now) -> now
      {:datetime, text, nil} when is_binary(text) -> nil
      _ -> format_clock("17:30", format)
    end
  end

  defp range_message(min, max, fmt) do
    cond do
      min && max ->
        gettext("Pick a time between %{min} and %{max}", min: fmt.(min), max: fmt.(max))

      min ->
        gettext("Pick a time at or after %{min}", min: fmt.(min))

      max ->
        gettext("Pick a time at or before %{max}", max: fmt.(max))

      true ->
        nil
    end
  end

  # ── The zone ────────────────────────────────────────────────────────

  # An IANA id goes to the browser as such (it resolves the offset per
  # instant); a legacy offset as fixed minutes.
  defp zone_attrs(zone) do
    if TimeZone.identifier?(zone),
      do: %{"data-zone": zone},
      else: %{"data-offset": div(TimeZone.offset_seconds(zone), 60)}
  end

  @doc false
  # How the zone is named to a person: `Europe/Tallinn`, `America/New York`,
  # `UTC`, `UTC+2`, `UTC−5`, `UTC+5:30`.
  def zone_name(zone) do
    if TimeZone.identifier?(zone) do
      String.replace(zone, "_", " ")
    else
      zone |> TimeZone.offset_seconds() |> utc_label()
    end
  end

  defp utc_label(0), do: "UTC"

  defp utc_label(seconds) do
    sign = if seconds < 0, do: "−", else: "+"
    minutes = div(abs(seconds), 60)
    hours = Integer.to_string(div(minutes, 60))

    case rem(minutes, 60) do
      0 -> "UTC#{sign}#{hours}"
      m -> "UTC#{sign}#{hours}:#{pad2(m)}"
    end
  end

  defp zone_suffix(true, zone), do: zone_name(zone)
  defp zone_suffix(text, _zone) when is_binary(text) and text != "", do: text
  defp zone_suffix(_, _zone), do: nil

  # The notice's sentences. `{time}` and `{zone}` are filled in by the hook
  # with the browser's local time and zone.
  defp notice_texts(given_zone, zone) do
    name = zone_name(zone)

    prefix =
      if given_zone in [nil, ""],
        do: gettext("Site time (%{zone}).", zone: name),
        else: gettext("Time in %{zone}.", zone: name)

    %{
      prefix: prefix,
      value: gettext("Your time: %{time} (%{zone}).", time: "{time}", zone: "{zone}"),
      empty: gettext("You are in %{zone}.", zone: "{zone}")
    }
  end

  # ── Attributes ──────────────────────────────────────────────────────

  defp split_rest(rest) do
    {value, text} = Enum.split_with(rest, fn {key, _} -> value_rest?(key) end)
    text = text |> Map.new() |> Map.drop([:disabled, :required, :readonly])
    text = if rest[:form], do: Map.put(text, :form, rest[:form]), else: text
    shared = Map.filter(rest, fn {key, _} -> key == :"phx-target" or phx_value?(key) end)
    {Map.merge(Map.new(value), shared), Map.merge(text, shared)}
  end

  defp value_rest?(key) when key in @value_rest, do: true
  defp value_rest?(key), do: String.starts_with?(to_string(key), "data-")

  defp phx_value?(key), do: String.starts_with?(to_string(key), "phx-value-")

  defp describedby(given, ids) do
    [given | ids]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  defp size_class("xs"), do: "input-xs"
  defp size_class("sm"), do: "input-sm"
  defp size_class(_), do: nil

  defp truthy?(value), do: value not in [nil, false, "false"]

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp derive_id(name) do
    case name |> to_string() |> String.replace(~r/[^A-Za-z0-9_-]+/, "-") |> String.trim("-") do
      "" -> "datetime-input"
      id -> id
    end
  end

  defp locale_tag(locale) do
    tag = String.replace(locale || Gettext.get_locale(PhoenixKitWeb.Gettext), "_", "-")
    if Regex.match?(~r/^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$/, tag), do: tag, else: "en"
  end
end
