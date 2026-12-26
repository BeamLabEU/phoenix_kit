# Your app's own data and notices in PhoenixKit Console

A site linked to a PhoenixKit Console (Settings → Console) can share more than
PhoenixKit's own figures:

- **Items**: your application declares its own statuses, numbers, lists and tables in one
  module, and the console shows them on the site's **Custom** tab, which appears once at
  least one of them is switched on.
- **Notices**: your code tells the console that something happened, in its own words
  (`PhoenixKit.ConsoleAgent.notify/2`: "Shelly signed out all accounts"), and the console
  tells its people.

Everything stays off until a site admin switches it on, on Settings → Console: the items
are grouped under "Custom (this app)", and notices have their own switch.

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
  heartbeat alone** (no values and nothing removed), and the settings page says so

`sensitivity: :business` keeps an item from people who see operations only;
`personal_data: true` stores it encrypted on the console and shows a warning on the switch.

## Notices

Your code decides when something is wrong, and says so:

```elixir
PhoenixKit.ConsoleAgent.notify("shelly.signed_out",
  level: :critical,
  title: "Shelly signed out all accounts",
  message: "Boilers can't be controlled until someone signs in again on the Devices page."
)

# Later, once it is fixed:
PhoenixKit.ConsoleAgent.resolve("shelly.signed_out", message: "Signed in again.")
```

- `key` names the condition: lowercase letters, digits and `_ . : -`, at most 80
  characters, not starting with `console.`. One key is one incident on the console: a
  second `notify/2` of an open key updates it, `resolve/2` closes it, and a `notify/2`
  after that opens a new one.
- `:level` is `:info`, `:warning` (the default) or `:critical`; `:title` (required, one
  line, at most 120 characters) and `:message` (optional, at most 1,000, line breaks kept)
  are plain text. Longer text is cut, with a warning in the log.
- It is cheap to call on every poll: a repeat of what the console was last told (same
  state and text) writes nothing. So the code that already watches the vendor can call
  `notify/2` whenever it sees the problem and `resolve/2` whenever it sees it gone.
- It answers `:ok` (queued, or nothing new), or `{:error, reason}`: `:invalid`,
  `:not_linked` (no console), `:not_shared` (notices are off for the link),
  `:console_unsupported` (the console is too old to take them), `:outbox_full` (50
  notices wait already).

Notices go out **inside the next check-in**, which `notify/2` brings forward to about 15
seconds after the last one, so they share its signature and its protection against a
copied database. Until the console has them they wait on the site, however long it is
down (nothing expires; Settings → Console shows how many wait and can discard them). A
notice the console refuses for good (its owner blocks the site's notices, or it isn't
valid) is listed there with the reason.

### On the console

The console keeps every notice, and shows them on the site's **Notices** tab, the open
critical and warning ones also above every tab of the site and on the site list. The text
is shown as plain text under "From <host>", the host of the address the site was linked
from; links in it are never clickable.

It tells the owners and operators of the site's organisation (not its viewers) when an
incident opens, rises to a higher level, and is resolved, through PhoenixKit
notifications: the bell always, and email, Telegram or push once a person turns that
channel on. Each level is its own type under **Console** in the notification settings
(Critical site notices, Site warnings, Site info notices), so a person can have critical
notices by Telegram and the rest in the bell only. A notification carries the console's
own heading, the site's host, the title and the start of the message, with links removed.

What the console's people control:

- each person can **mute** a site's notices (its "stopped checking in" alert is muted on
  its own, on the site's Settings)
- the organisation's owners can **block** a site's notices, and set the **lowest level**
  that tells anyone (warning by default: info notices are kept and shown, nobody is told)
- a site that sends more than its limits (60 notices an hour, 10 that tell people an
  hour, 100 open at once) is **held**: its notices are still kept and shown, nobody is told
  for an hour, and the owners are told once that it is held

Notices are kept until an owner deletes them, or the site's organisation goes.

The console also alerts by itself, with nothing to declare, when a site **stops checking
in**: a site that is down can't send a notice.

## Example: a smart-home service

A service controlling boilers through a vendor cloud wants to know at once when the vendor
signs its accounts out (it once went unnoticed for a day and a half), and to see its
devices and who is signed in.

```elixir
defmodule NordSwitch.ConsoleItems do
  @moduledoc "What the site shares with its PhoenixKit Console (Settings -> Console)."

  # Static data only: this runs on every check-in.
  def console_items do
    [
      %{key: "app.shelly_sign_in", kind: :status, title: "Shelly sign-in",
        description: "Whether the site can reach the Shelly cloud",
        sensitivity: :ops, priority: :high, collect: {__MODULE__, :shelly_sign_in}},
      %{key: "app.devices_online", kind: :stat, title: "Devices online",
        unit: "devices", sensitivity: :ops, collect: {__MODULE__, :devices_online}},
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

The token keeper, which already sees every answer from the vendor, says what happened:

```elixir
defmodule NordSwitch.Shelly.TokenKeeper do
  # ...

  defp handle_vendor_answer({:error, :invalid_token}, state) do
    PhoenixKit.ConsoleAgent.notify("shelly.signed_out",
      level: :critical,
      title: "Shelly signed out all accounts",
      message: "Boilers can't be controlled. Sign in again on the Devices page."
    )

    %{state | health: {:needs_reauth, DateTime.utc_now()}}
  end

  defp handle_vendor_answer({:ok, _}, state) do
    PhoenixKit.ConsoleAgent.resolve("shelly.signed_out", message: "Signed in again.")
    %{state | health: :ok}
  end
end
```

Within about 15 seconds the owners and operators get "Critical site notice:
nordswitch.eu reports: Shelly signed out all accounts — Boilers can't be controlled. Sign
in again on the Devices page." in the bell, and by Telegram if they turned that on for
critical notices. The status card on the Custom tab shows the detail meanwhile. Once
someone signs in again, `resolve/2` closes the incident and tells the same people.

On Settings → Console, **Turn on all (except personal data)** switches on the Custom items
in one go; the signed-in users table, which holds email addresses, is switched on by
itself.

## Older consoles

A console without notices doesn't say it takes them: `notify/2` answers
`{:error, :console_unsupported}`, nothing is kept for it, and Settings → Console says so.
Items work with any console; the oldest ones show them on an "App" tab.
