# PR #1162: Add a shared module migration-chain helper (ModuleChain)

**Author:** mdon
**Reviewer:** Claude
**Date:** 2026-12-30
**Reviewed at:** 1b8abd3b7, merged onto `main` at 070e06394 together with #1161, #1163 and #1164
**Verdict:** merged, no code change needed

No bugs found.

## Checked

- **A failed read is never `0`.** Errors, raises, exits, throws and rows of another shape all become `UnreadableError`. `PhoenixKit.Migrations.Modules.describe/2` turns that into status `:error`, and `pending/1` takes only `:not_installed` and `:needs_update`, so `mix phoenix_kit.update` writes no migration for it.
- **`pg_catalog` instead of `information_schema`** finds a table the role has no privilege on.
- **Everything put into SQL is checked** (prefix, table, constraint name, marker prefix); `add_sql` is documented as trusted.
- **The manifest generator:** core's own manifest keeps the inline template; the delegating form calls functions public since core 2.0, and `--check` compares both.
- Nothing in core calls the new module yet, so no installation changes until a module switches over.

## IMPROVEMENT - MEDIUM: the guide did not mention it (fixed)

`external-module-development.md` had nothing on a module's migration chain. Added a short section that points to `ModuleChain`.

## For the modules that switch over

- A module must keep its marker format and unmarked version exactly, or installed sites re-run or skip versions.
- A prefix with capital letters, which some module copies accepted, is refused. Core's own install refuses it too.

## Verification

See #1164's review. The privilege test (`:requires_createrole`) is excluded here as well: the role has no CREATEROLE.
