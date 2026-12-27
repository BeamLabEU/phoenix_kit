# The console's site side leaves core (2026-12-27)

Part of the #1118 split. The site half of PhoenixKit Console (`PhoenixKit.ConsoleAgent`:
linking, check-ins, items, notices, the live client, the wake-up route, Settings →
Console) moves out of core into the `phoenix_kit_console` package, which already holds
the console half. Core keeps nothing of the console but a deprecated no-op worker and the
handover of one table.

## Why

The review of #1118 asked why every watched site has to carry the console. The answer
we took is the opposite split: core carries no console code at all, and the package has
both halves, with hosting a console a switch that is off by default ("site only"). One
package, one signing implementation (`PhoenixKitConsole.Crypto` / `Envelope`), one
migration chain; a watched site adds `{:phoenix_kit_console, "~> 0.2"}` and leaves
hosting off.

Nobody runs the console in production, so the site side goes in one step rather than a
deprecation cycle.

## What leaves core

- `lib/phoenix_kit/console_agent.ex` and `lib/phoenix_kit/console_agent/*` (except the
  shim below), `PhoenixKitWeb.ConsoleWakeController`, `PhoenixKitWeb.Live.Settings.Console`,
  and their tests.
- The two supervisor children (the live registry and supervisor), the `/console/wake`
  route, the Settings → Console routes and subtab, the settings catalog entry and the
  admin permission entry.
- The watchdog cron line: from `config/config.exs`, from the Oban config template and
  from `@worker_cron_entries`. `mix phoenix_kit.update` also removes it from a host's
  existing crontab (`ObanConfig.drop_retired_cron_entries/2`), or says to remove it by
  hand when the line isn't in the shape it wrote.
- Core's own query for the link key in `KeyRotation`: the package declares the column
  through `encrypted_columns/0` (the key-rotation PR this one depends on). While no
  installed module declares it (a linked site that upgraded core and hasn't added the
  package yet), core still rotates it as a handed-over column, so the key isn't left
  under a secret the admin is about to retire.

`console_items/0` was never a callback of `PhoenixKit.Module`: modules declare it
duck-typed (Web Analytics, hello_world), and the package reads it the same way. Nothing to
remove or keep in the behaviour.

## What stays

- **`PhoenixKit.ConsoleAgent.WatchdogWorker`**, a no-op. Oban's cron plugin refuses to
  start when a crontab entry names a module that isn't loaded, so a host that upgrades
  core before running `mix phoenix_kit.update` (which removes the line) would not boot
  without it. It goes in core 4.0.
- **V240**, unchanged. It is released, so it stays in the chain and still creates
  `phoenix_kit_console_agent_links` on a fresh install. Its `down` still drops the table,
  as before; rolling core back below 240 is no different from before this change.

## The table handover

`phoenix_kit_console_agent_links` holds a linked site's key and chain token, so nothing
drops or rewrites it:

1. `ModuleOwnedTables` lists it under `phoenix_kit_console` instead of `@core_tables`,
   and `handed_over/0` records that V240 created it. `ExpectedSchema.objects/1` filters
   module-owned tables out, so `mix phoenix_kit.doctor` and `mix phoenix_kit.repair` stop
   checking it in core's manifest; `created_table_names/0` still lists it, because V240
   still creates it.
2. The package's V12 runs the same `CREATE TABLE … IF NOT EXISTS` and indexes: a no-op on
   every host where core already made it, and the builder where core one day stops. The
   package's tests prove the two builds are identical (`ModuleChainCheck`). Its `down`
   keeps the table.
3. The package's watchdog renames waiting jobs of core's
   `PhoenixKit.ConsoleAgent.CheckInWorker` to its own worker, so a linked site goes on
   checking in after the upgrade.

## What an existing site sees on upgrade

- **Not linked to a console** (every install today): nothing. The table stays empty, the
  shim never runs once `update` removed the cron line, and the doctor says "Not linked to
  a console".
- **Linked, and adds the package**: `mix deps.get && mix phoenix_kit.update --yes`; the
  link carries on with the same key and chain, nothing needs linking again.
- **Linked, without the package**: the site stops checking in (the console shows it as
  not checking in after a while). `mix phoenix_kit.update` and `mix phoenix_kit.doctor`
  both say: this site has N console links; add `{:phoenix_kit_console, "~> 0.2"}`.
  Nothing is deleted.

## Order

1. The key-rotation PR (`encrypted_columns/0`), which this one is based on.
2. This PR; then the core release (the one without `ConsoleAgent`).
3. `phoenix_kit_console` 0.2 with its floor raised to that release. The released console
   0.1.0 accepts core `< 4.0` and calls `PhoenixKit.ConsoleAgent.Crypto` / `Envelope`, so
   0.1.0 breaks on the new core: 0.2 has to ship with it. Retiring 0.1.0 on Hex is Max's
   call.
4. Web Analytics and hello_world, whose comments and tests name the package now; their
   code is duck-typed and works before or after.

## Later

- Core still lists `websockex`, which only the site side used. Dropping it changes the
  lock of every consumer that relies on it transitively, so it is left for a separate
  change.
- The shim and the `@retired_cron_workers` entry go in core 4.0.
