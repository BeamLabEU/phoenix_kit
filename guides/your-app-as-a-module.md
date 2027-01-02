# Your App as a Module

Several of PhoenixKit's hooks are callbacks of the `PhoenixKit.Module`
behaviour rather than config keys: what to clean up when an account is
deleted, which notification types exist, which Oban jobs run on a schedule,
which tables point at stored files, and which tabs to add to the profile
settings page. Feature packages such as `phoenix_kit_posts` implement them.
**Your application can implement them too**, and that is usually less work
than rebuilding them by hand: your own notification-preferences table, your own
GenServer timers, or a cleanup script you only discover you needed when the
first account is deleted and your tables keep its rows.

## Quick start

```elixir
# lib/my_app/kit.ex
defmodule MyApp.Kit do
  use PhoenixKit.Module

  # The five required callbacks. A host feature is normally always on, so
  # enabled?/0 can simply answer true and the toggles can do nothing.
  @impl true
  def module_key, do: "my_app"

  @impl true
  def module_name, do: "My App"

  @impl true
  def enabled?, do: true

  @impl true
  def enable_system, do: :ok

  @impl true
  def disable_system, do: :ok

  # Then only the hooks you need — see below.
  @impl true
  def before_user_delete(user_uuid) do
    MyApp.Accounts.delete_everything_owned_by(user_uuid)
  end
end
```

**You don't need to register it.** `use PhoenixKit.Module` stores a marker in the
compiled `.beam`, and `PhoenixKit.ModuleDiscovery` scans every application on
the code path whose `.app` file lists `:phoenix_kit`. Your app's `.app` lists it,
because Mix adds every runtime dependency to `applications`. Listing the module
explicitly still works and does no harm. It is also the fallback when a scan
can't see the module (for example, a module that lives in an app without a
`:phoenix_kit` dependency):

```elixir
# config/config.exs
config :phoenix_kit, modules: [MyApp.Kit]
```

The module shows up on the admin Modules page like any other module. Keep the
module key unique. It shares a namespace with every installed PhoenixKit module.

## The hooks hosts reach for most

Every callback is documented on `PhoenixKit.Module`. These are the ones a host
application usually wants:

| Callback | What it does for you |
|---|---|
| `before_user_delete/1` | Called with the user's uuid **before** the user row is deleted, while related rows still exist. Use it for cleanup the database cascades can't do: rows without a foreign key to the users table, files on disk, external accounts. Best-effort: a hook that raises is logged and does not stop the deletion. Called for every discovered module, enabled or not. |
| `sign_in_credentials/2` | If your app keeps anything of its own that signs a person in (a device token, an eID identity), count it (`:count`) and end it (`:end`), answering the number. Core calls it when it ends every way into an account and after a mailed password reset; without it the account's [email proof](email-proof.md) claims that nobody else can sign in while your credential still can. Called for every discovered module, enabled or not. |
| `notification_types/0` | Notification types (and sub-types) your app sends. They appear on each user's notification preferences page, and PhoenixKit stores and honours the user's choices. You don't need a preferences table of your own. |
| `oban_crons/0` | `{cron, worker}` pairs. `mix phoenix_kit.install` and `mix phoenix_kit.update` write any entries missing from your Oban crontab, as they do for core's own workers. Entries are written whether or not the module is enabled; one written while `enabled?/0` answers `false` gets a comment line above it that names the worker and says so, and is named in the task output (comment the entry's line out to decline it); the worker should do nothing while the module is off. See `PhoenixKit.ObanCrons`. Declare the queue in `oban_queues/0` or use a core queue. |
| `file_references/0` | `{table, condition}` pairs naming the tables that point at stored files, so the storage orphan check never treats a file your app uses as an orphan. |
| `profile_settings_tabs/0` | Extra tabs on the user's profile settings page, rendered by your own LiveView. |
| `sign_in_providers/0` | The Google, GitHub or Facebook sign-in served by your module: PhoenixKit runs the sign-in (routes, session, accounts) and your `PhoenixKit.SignInProvider.Handler` only talks to the provider. A key PhoenixKit does not know is ignored with a warning. With at least one valid entry, your module's `sign_in_methods/0` is not read. See `PhoenixKit.SignInProvider`. |
| `sign_in_methods/0` | Extra buttons on the log-in and registration pages, each a plain link to a controller of your own that starts a sign-in flow. See `PhoenixKit.SignInMethod`. |
| `children/0` | Processes to start under PhoenixKit's supervisor. |
| `admin_tabs/0` | Admin sidebar tabs. For a host, `config :phoenix_kit, :admin_dashboard_tabs` is the lighter option. See [Custom Admin Pages](custom-admin-pages.md). |

## Notification types of your own

A type is one line on each user's notification settings. Beside its label and
actions it can say how your app wants it handled:

```elixir
def notification_types do
  [
    %{
      key: "orders",
      label: "Your orders",
      description: "What happens to an order you placed",
      actions: [],
      # By email until the person switches it off. Without this, email is off
      # until they switch it on.
      channel_defaults: %{"email" => true},
      # Only buyers see these lines on the settings screens.
      shown_to: {MyApp.Notifications, :shown_to?},
      # Each reader's text, in their language.
      render: {MyApp.Notifications, :render},
      # Your own template instead of the kit's email.
      email: {MyApp.Notifications, :email},
      sub_types: [
        %{key: "confirmed", label: "Confirmed", actions: ["order.confirmed"]},
        %{key: "delayed", label: "Delayed", actions: ["order.delayed"]}
      ]
    }
  ]
end
```

```elixir
# MyApp.Notifications
def shown_to?(scope, _key), do: PhoenixKit.Users.Auth.Scope.has_role?(scope, "Buyer")

# `notification.activity` is loaded. Called for every row of the inbox: no slow queries.
def render(notification, _locale) do
  number = notification.activity.metadata["number"]
  %{text: gettext("Order %{number} is confirmed.", number: number), link: "/orders/#{number}"}
end

# Called in the delivery job, in the reader's language.
def email(notification, _user) do
  case Orders.get(notification.activity.resource_uuid) do
    nil -> :skip
    order -> {:template, "order_confirmed", %{"number" => order.number}, []}
  end
end
```

`render` and `email` run with the reader's language set for every Gettext backend.
`email` may also answer `:default` for the kit's own email. The template gets
`reason`, `settings_url` and `settings_label` as well, for a "You get this
because…" line. The kit picks the address, sends nothing to an unconfirmed account
while the site requires confirmation, and retries a failed send. A user who chose
a digest gets the kit's summary instead.

A template that links to the record takes its address from
`PhoenixKit.Notifications.OpenLink.url(notification, user)`, which also covers
"Notifications for a company" below.

`default` (on unless you say `false`) is the inbox only. The inbox and each channel
are separate: someone can mute the inbox and keep the email.

To send, log one activity and name its readers. Do it in a job that you insert in
the transaction of the change, so a rollback sends nothing. Don't call
`fan_out_from_activity/2` inside your own transaction:

```elixir
def perform(%Oban.Job{args: %{"order" => uuid}}) do
  order = Orders.get!(uuid)

  {:ok, entry} =
    PhoenixKit.Activity.log("orders", "order.confirmed",
      resource_type: "order",
      resource_uuid: order.uuid,
      metadata: %{"number" => order.number}
    )

  PhoenixKit.Notifications.fan_out_from_activity(entry, Orders.reader_uuids(order))
  :ok
end
```

A person named as the activity's `actor_uuid` is not told about their own action.

Types your site has no use for can be taken off the settings screens, core's too:

```elixir
config :phoenix_kit, :hidden_notification_types, ["posts", "comments.reactions"]
```

And the types can be put in the order your users need them. `:rest` is where every
type you do not name goes:

```elixir
config :phoenix_kit, :notification_type_order,
  ["orders", "comments", :rest, "account", "security"]
```

What each type does before a person has chosen anything is yours to set as well, for
core's types and a module's. `"inapp"` is the inbox, any other key a channel:

```elixir
config :phoenix_kit, :notification_type_defaults, %{
  "security" => %{"inapp" => false, "email" => true},
  "mentions" => %{"email" => true}
}
```

A stored choice always wins, and what you do not name stays as declared. A type's
channels reach its sub-types too, except where a sub-type declares its own. People who
never touched a switch get the new defaults at once.

A new sign-in and a passkey added or removed always have the kit's own email, whatever
the switches say, so they are never sent by the email channel as well. (New sign-ins
are only watched with "new sign-in alerts" on in the site's settings.)

## Notifications for a company

Someone who acts for an organization gets notifications on their own account, while the
order belongs to the organization and opens only when they act for it. Say which
organization a notification is for, and its link asks "Switch and open" first. Whoever
already acts for that organization goes straight to the order.

For what your own code logs, name it in the metadata:

```elixir
metadata: %{"number" => order.number, "notification_organization_uuid" => order.company_uuid}
```

When it differs per person, or the notification is not yours (a mention in a comment
thread), answer it on the handler of the record's `resource_type`, registered through
`resource_links/0` or `:comment_resource_handlers`. Its answer replaces the metadata:

```elixir
# The company this person acts for to open the order, or nil when they open it
# as themselves (your own staff). opts: [user_uuid: …, resource_type: "order"]
def notification_organization(order_uuid, opts) do
  unless MyApp.Staff.member?(opts[:user_uuid]), do: Orders.company_uuid(order_uuid)
end
```

It counts only for someone who may act for that organization; anyone else gets the plain
link. It is asked when the notification is sent or clicked and again when the link is
opened. The link does not expire and gives no access of its own.

## Keeping preferences in `custom_fields`

If your per-user preferences live in the user's `custom_fields` JSONB column,
write them with `PhoenixKit.Users.Auth.merge_user_custom_fields/3` and remove
them with `PhoenixKit.Users.Auth.delete_user_custom_field/3`. Do **not** write
them with `update_user_custom_fields/3`. It replaces the whole column with the
map you pass, and PhoenixKit keeps its own keys in that column
(`notification_preferences`, `preferred_locale`, `start_page`). A struct loaded
in `mount/3` and saved later through the replace function silently rolls those
keys back. Prefix your own keys (for example `"my_app_theme"`) so they can
never collide with core's or another module's.

## Reference files

- `lib/phoenix_kit/module.ex`: the behaviour, with every callback documented
- `lib/phoenix_kit/module_discovery.ex`: how modules are found
- `lib/phoenix_kit/module_registry.ex`: the runtime registry
- `lib/phoenix_kit/oban_crons.ex`: how `oban_crons/0` reaches your config
