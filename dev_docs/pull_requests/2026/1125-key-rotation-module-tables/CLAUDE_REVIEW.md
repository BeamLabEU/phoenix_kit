# PR #1125: key rotation for module tables (part of the split of #1118)

- Author: mdon
- Reviewed: 2026-12-27, merged onto `main` at `963cb3655` in a scratch worktree
- Head: `94932219d`

Verdict: sound. Only documentation was fixed.

## Findings of the #1118 review that belong here

- **L5** (a column that is not migrated yet crashes the rotation; names not quoted): fixed. Missing tables and columns are skipped with a note, every name is checked and quoted, and a column that is not text refuses the rotation before anything is written.

## IMPROVEMENT - MEDIUM

### Two documents said that module values are never rotated (FIXED)

The docs of `Encryption.encrypt_value/1` and the last section of the `rotate_key` task still said that the rotation covers core's rows only, which is what this PR changes. A module author reading the first would not learn of `encrypted_columns/0`. Both now name the callback, and `KeyRotation`'s moduledoc mentions the module columns.

### `phoenix_kit_photos` encrypts a column and does not declare it (FIXED in that package)

`phoenix_kit_photo_site_logins.cookies` holds `enc:v1:` values (`fetches/site_logins.ex`). Without `encrypted_columns/0` a key rotation leaves people's saved site logins unreadable, and they have to enter them again. The task does warn and names the package. The fix there is one function: `[{"phoenix_kit_photo_site_logins", "uuid", "cookies"}]`. Added on that package's `main` in `b954627` (2026-12-27), not published yet. It can ship before this core release, as a plain function nobody calls.

`phoenix_kit_console` already declares its two columns, in the shape this PR expects. No other package calls the encryption directly.

## To know before the release

A script that runs `mix phoenix_kit.integrations.rotate_key` without `--yes` now stops at a question when a module that declares no column is installed. The CHANGELOG should say so.

## Checked and found sound

- All values, core's and the modules', are decrypted before the first write, in one transaction.
- Rows are locked in a fixed order. The dry run takes no lock.
- Values without the `enc:v1:` prefix are neither read nor written.
- Disabled modules are covered too.

## Checks

1,428 tests and 8 doctests (key rotation, encryption, module registry): 0 failures. Compile with warnings as errors, format, credo and dialyzer pass. No new texts. The full suite runs once, on all the split PRs together.
