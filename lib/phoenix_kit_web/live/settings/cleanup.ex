defmodule PhoenixKitWeb.Live.Settings.Cleanup do
  @moduledoc """
  The "Automatic cleanup" tab of Settings → General: the opt-in switches
  (`PhoenixKit.Settings.prune_enabled?/1`) that no other page has. The rest of
  `PhoenixKit.Settings.AutomaticDeletions` is on the Media and Authorization
  pages, which the tab links to.

  A form of its own, not part of the General form: that one posts every key on
  each save, and its "Reset" leaves this tab alone. Only what the person changed is
  written, so an unset `notifications_retention_days` keeps following
  `activity_retention_days`.
  """
  use PhoenixKitWeb, :live_component
  use Gettext, backend: PhoenixKitWeb.Gettext

  alias PhoenixKit.Activity
  alias PhoenixKit.API.Confirm
  alias PhoenixKit.Jobs
  alias PhoenixKit.Notifications
  alias PhoenixKit.Settings
  alias PhoenixKitWeb.Actor

  @activity Activity.PruneWorker.enabled_key()
  @notifications Notifications.PruneWorker.enabled_key()
  @jobs Jobs.PruneWorker.enabled_key()
  @approvals Confirm.approvals_prune_key()
  @switches [@activity, @notifications, @jobs, @approvals]

  @activity_days "activity_retention_days"
  @notifications_days "notifications_retention_days"
  @jobs_days "job_runs_retention_days"
  @days [@activity_days, @notifications_days, @jobs_days]
  @max_days 3650

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    # Read once: a re-render of the page must not drop unsaved edits.
    {:ok, if(socket.assigns[:saved], do: socket, else: load(socket))}
  end

  @impl true
  def handle_event("change", %{"cleanup" => params}, socket) when is_map(params) do
    {:noreply, socket |> assign(:values, merge(socket, params)) |> assign(:notice, nil)}
  end

  def handle_event("change", _params, socket), do: {:noreply, socket}

  def handle_event("save", %{"cleanup" => params}, socket) when is_map(params) do
    values = merge(socket, params)
    changed = Map.reject(values, fn {key, value} -> socket.assigns.saved[key] == value end)
    socket = assign(socket, :values, values)

    if Enum.all?(@days, &(not Map.has_key?(changed, &1) or valid_days?(changed[&1]))) do
      {:noreply, save(socket, changed)}
    else
      {:noreply,
       assign(socket, :notice, {:error, gettext("Enter a whole number of days from 1 to 3650.")})}
    end
  end

  def handle_event("save", _params, socket), do: {:noreply, socket}

  defp save(socket, changed) do
    opts = Actor.opts(socket) ++ [source: "settings"]

    case Settings.update_settings_batch(changed, opts) do
      {:ok, _} ->
        socket |> load() |> assign(:notice, {:success, gettext("Settings updated successfully")})

      _error ->
        assign(socket, :notice, {:error, gettext("The settings could not be saved.")})
    end
  end

  defp load(socket) do
    saved =
      @switches
      |> Map.new(&{&1, to_string(Settings.prune_enabled?(&1))})
      |> Map.merge(%{
        @activity_days => to_string(Activity.retention_days()),
        @notifications_days => to_string(Notifications.retention_days()),
        @jobs_days => to_string(Jobs.PruneWorker.retention_days())
      })

    assign(socket,
      saved: saved,
      values: saved,
      notice: nil,
      notifications_days_set?: notifications_days_set?()
    )
  end

  # `Notifications.retention_days/0` follows the activity log's days while
  # `notifications_retention_days` holds no positive whole number.
  defp notifications_days_set? do
    case Integer.parse(Settings.get_setting(@notifications_days, nil) || "") do
      {n, _} when n > 0 -> true
      _ -> false
    end
  end

  @doc """
  The hint under a "Keep records for (days)" field whose clean-up switch is
  off: the field stays editable, and the number waits for the switch. `nil`
  while the switch is on. The Media and Authorization pages use it too, so
  the three pages say the same.
  """
  @spec days_hint(boolean()) :: String.t() | nil
  def days_hint(true), do: nil
  def days_hint(false), do: gettext("Used once the switch is on.")

  # Only the keys of this form, whatever the client sends.
  defp merge(socket, params) do
    switches =
      params |> Map.take(@switches) |> Map.new(fn {k, v} -> {k, to_string(v == "true")} end)

    days =
      for {key, value} <- Map.take(params, @days), is_binary(value), into: %{} do
        {key, String.trim(value)}
      end

    socket.assigns.values |> Map.merge(switches) |> Map.merge(days)
  end

  defp valid_days?(value),
    do: value =~ ~r/\A[0-9]{1,4}\z/ and String.to_integer(value) in 1..@max_days

  defp row_hint(row, values) do
    [days_hint(values[row.key] == "true"), row[:follows]]
    |> Enum.filter(&is_binary/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " ")
    end
  end

  # Whether this save starts a deletion that is not running now.
  defp switching_on?(saved, values),
    do: Enum.any?(@switches, &(values[&1] == "true" and saved[&1] != "true"))

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        rows: [
          %{
            key: @activity,
            days: @activity_days,
            label: gettext("Delete old activity log entries"),
            description:
              gettext(
                "Entries marked as permanent are always kept. Notifications that point to a deleted entry are deleted with it."
              )
          },
          %{
            key: @notifications,
            days: @notifications_days,
            label: gettext("Delete old notifications"),
            description:
              gettext(
                "Deletes the notifications older than the days below, read or not. Those of a deleted activity log entry go with it."
              ),
            follows:
              !assigns.notifications_days_set? &&
                gettext("Follows the activity log's days until you save a number here.")
          },
          %{
            key: @jobs,
            days: @jobs_days,
            label: gettext("Delete the history of finished jobs"),
            description: nil
          },
          %{
            key: @approvals,
            days: nil,
            label: gettext("Delete decided API approvals after 30 days"),
            description: gettext("Approvals that are still waiting are always kept.")
          }
        ],
        confirm?: switching_on?(assigns.saved, assigns.values)
      )

    ~H"""
    <div id={@id}>
      <.form
        for={%{}}
        as={:cleanup}
        id={"#{@id}-form"}
        phx-change="change"
        phx-submit="save"
        phx-target={@myself}
        class="space-y-6"
      >
        <p class="text-sm text-base-content/70">
          {gettext(
            "Everything here is off by default, and an update never switches it on. A daily run permanently deletes the records older than the days you set."
          )}
        </p>

        <div :for={row <- @rows} class="space-y-2">
          <.checkbox
            id={"#{@id}-#{row.key}"}
            name={"cleanup[#{row.key}]"}
            checked={@values[row.key] == "true"}
            label={row.label}
          >
            <:description :if={row.description}>{row.description}</:description>
          </.checkbox>
          <div :if={row.days} class="max-w-xs">
            <.input
              id={"#{@id}-#{row.days}"}
              type="number"
              min="1"
              max="3650"
              name={"cleanup[#{row.days}]"}
              value={@values[row.days]}
              label={gettext("Keep records for (days)")}
              hint={row_hint(row, @values)}
            />
          </div>
        </div>

        <p class="text-sm text-base-content/70">
          {gettext(
            "The trash, the bucket log and failed sign-ins have their switches on these pages:"
          )}
          <.pk_link
            id={"#{@id}-media-link"}
            navigate="/admin/settings/media?tab=configuration"
            class="link"
          >{gettext("Media")}</.pk_link>,
          <.pk_link
            id={"#{@id}-authorization-link"}
            navigate="/admin/settings/authorization?tab=sessions"
            class="link"
          >{gettext("Authorization")}</.pk_link>
        </p>

        <div
          :if={@notice}
          id={"#{@id}-notice"}
          role="status"
          class={[
            "alert text-sm",
            if(elem(@notice, 0) == :error, do: "alert-error", else: "alert-success")
          ]}
        >
          {elem(@notice, 1)}
        </div>

        <button
          type="submit"
          class="btn btn-primary"
          disabled={@values == @saved}
          data-confirm={
            @confirm? &&
              gettext(
                "The next daily run will permanently delete the old records of everything you switched on. Continue?"
              )
          }
        >
          {gettext("Save")}
        </button>
      </.form>
    </div>
    """
  end
end
