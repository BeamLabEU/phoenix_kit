# Your app's own data and alerts in PhoenixKit Console

A site linked to a PhoenixKit Console (Settings → Console) can share more than
PhoenixKit's own figures. Your application declares **its own items** (statuses, numbers,
lists, tables) in one module; the console shows them on the site's **Custom** tab, which
appears once at least one of them is switched on. An item can also ask the console to
**alert** its people when it needs attention.

Everything stays off until a site admin switches it on, on Settings → Console, where your
items are grouped under "Custom (this app)".

## Declaring the items

```elixir
# config/config.exs
config :phoenix_kit, console_items: MyApp.ConsoleItems
```

```elixir
defmodule MyApp.ConsoleItems do
  def console_items do
    [
      %{key: "app.orders_waiting", kind: :stat, title: "Orders waiting", unit: "orders",
        sensitivity: :ops, collect: {__MODULE__, :orders_waiting}}
    ]
  end

  def orders_waiting, do: MyApp.Orders.count_waiting()
end
```

Each item is the same map a PhoenixKit module declares (`PhoenixKit.ConsoleAgent.Items`
has every field and the kinds: `:stat`, `:status`, `:key_values`, `:series`, `:table`).
For the host application:

- keys start with `"app."` (at most 120 bytes); others are dropped with a warning, and so
  is a key declared twice
- `:report` items are not available to the host (a report would replace the whole tab)
- `console_items/0` runs on every check-in: **return static data**, with no database or
  network calls in it
- each `collect` function runs at check-in, concurrently, with 3 s to answer (`timeout:`
  up to 15 s): **read local state** your app already keeps, never call a slow or remote
  service from it. A collector that raises or times out shows as an error on its card
- if `console_items/0` raises, or the module can't be loaded, the check-in carries **the
  heartbeat alone** (no values and nothing removed), the settings page says so, and the
  console's "not reported" alert tells its people (below)

`sensitivity: :business` keeps an item from people who see operations only;
`personal_data: true` stores it encrypted on the console and shows a warning on the switch.

## Alerts

Add `notify:` to an item read at every check-in:

- `notify: :error` (or `true`): alert when its attention is `error`
- `notify: :warning`: alert when it is `warning` or `error`

The console alerts after **two bad readings in a row** (about two minutes at the default
60 s check-in) and says it is back to normal after two good ones. It tells the owners and
operators of the site's organisation, not its viewers, through PhoenixKit notifications:
the bell always, and email, Telegram or push once a person turns that channel on for
**Console → Site alerts** in their notification settings. The Custom tab shows each person
what they get, with a **Send test alert** button.

`notify` is ignored (with a warning) on an `hourly` or `daily` item and on one with
personal data. A console keeps at most 10 notify items per site.

The notification never carries the site's own text except the item's **title** (cut to 80
characters, links removed). Title the item for what the alert means ("Shelly sign-in",
not "Status"); the detail ("expired since 14:25") is on the card.

The console also alerts by itself, with nothing to declare, when a site **stops checking
in**, and when a notify item has **not been reported** for a while (its collector keeps
failing, or the manifest stopped reaching the console).

## Example: a smart-home service

A service controlling boilers through a vendor cloud wants to know at once when its cloud
sign-in expires (it once went unnoticed for a day and a half), and to see its devices and
who is signed in.

```elixir
defmodule NordSwitch.ConsoleItems do
  @moduledoc "What the site shares with its PhoenixKit Console (Settings -> Console)."

  # Static data only: this runs on every check-in.
  def console_items do
    [
      %{key: "app.shelly_sign_in", kind: :status, title: "Shelly sign-in",
        description: "Whether the site can reach the Shelly cloud",
        sensitivity: :ops, priority: :high, notify: :error,
        collect: {__MODULE__, :shelly_sign_in}},
      %{key: "app.devices_online", kind: :stat, title: "Devices online",
        unit: "devices", sensitivity: :ops, notify: :warning,
        collect: {__MODULE__, :devices_online}},
      %{key: "app.devices_total", kind: :stat, title: "Devices", unit: "devices",
        sensitivity: :ops, every: :hourly, collect: {__MODULE__, :devices_total}},
      %{key: "app.boilers", kind: :key_values, title: "Boilers",
        sensitivity: :ops, collect: {__MODULE__, :boilers}},
      %{key: "app.signed_in_users", kind: :table, title: "Signed-in users",
        sensitivity: :business, personal_data: true, every: :hourly,
        collect: {__MODULE__, :signed_in_users}}
    ]
  end

  # The account state the token keeper stores: read it, don't ask Shelly here.
  def shelly_sign_in do
    case NordSwitch.Shelly.account_health() do
      :ok ->
        {:ok, "Signed in"}

      {:needs_reauth, since} ->
        {:error,
         "Expired since #{Calendar.strftime(since, "%d %b %H:%M UTC")}. Sign in again on the Devices page."}
    end
  end

  def devices_online do
    %{online: n, total: t} = NordSwitch.Devices.counts()
    %{value: n, attention: if(n < t, do: :warning, else: :ok)}
  end

  def devices_total, do: NordSwitch.Devices.counts().total

  # While the cloud is unreachable a relay's state is unknown, not "off".
  def boilers do
    pairs = for b <- NordSwitch.Boilers.list(), do: {b.name, boiler_text(b)}
    unknown? = Enum.any?(pairs, &match?({_, "Unknown" <> _}, &1))
    %{pairs: pairs, attention: if(unknown?, do: :warning, else: :ok)}
  end

  def signed_in_users do
    rows =
      for u <- NordSwitch.Accounts.recently_active(limit: 50),
          do: [u.name, u.email, u.last_seen_label]

    %{columns: ["Name", "Email", "Last active"], rows: rows}
  end

  defp boiler_text(%{state: nil}), do: "Unknown (cloud unreachable)"
  defp boiler_text(%{state: state}), do: to_string(state)
end
```

When the vendor answers `invalid_token`, the next check-in reads `app.shelly_sign_in` as
`error` and the one after confirms it: the owners and operators get "Shelly sign-in on
nordswitch.eu needs attention" in the bell (and by email or Telegram if they turned that
on). `app.devices_online` raises its own warning while devices are offline. After signing
in again, two good readings send "Shelly sign-in on nordswitch.eu is back to normal".

On Settings → Console, **Turn on all (except personal data)** switches on the Custom items
in one go; the signed-in users table, which holds email addresses, is switched on by
itself.

## Older consoles

A console without alerts shows the items as cards (on an "App" tab on the oldest ones) and
alerts nobody; the settings page says "This console doesn't send alerts" while a notify
item is on. A console that gains alerts asks every site for its list of items once, on
its first check-in after the upgrade.
