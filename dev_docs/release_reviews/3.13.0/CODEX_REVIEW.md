# PhoenixKit 3.13.0 release review — Codex

Reviewed on 2026-12-20. The review began at `5197f345e` and covered changes
since `v3.12.0`. The final package check ran at `d1605ad4d`. The later Console
changes in `0c91a89d5` are covered in [Gemini's review](GEMINI_REVIEW.md).

## Verdict

All seven release checks passed on the reviewed revision. The full PostgreSQL
run had four timeouts. All four passed on a serial rerun with the original
seed. The parallel run remains a reliability concern.

The review covered the Console agent and CLI rename, V240 and V241,
organization relationships, the API and MCP switches, the Modules page,
the permissions matrix, OAuth sign-in, translations and Hex packaging.

## Findings fixed in `051e24cf4`

### BUG - HIGH — Console sharing could resume before the console released a hold

A failed heartbeat replaced a fork or quarantine verdict with `error`.
Pausing locally could also overwrite the verdict. The next check-in could
then include shared data. A socket running on another node could renew its
lease because the disconnect message only reached the local node.

The agent now preserves the hold during failures and pause/resume. Live
lease acquisition, renewal, reconnects and data collection all check the
stored verdict. The first acknowledged heartbeat clears the hold.

### BUG - MEDIUM — Stale Console actions could change a newer link state

An old confirmation could reactivate a paused link. An old pause or resume
could override a revocation. A settings update could raise after another
administrator forgot the link. State changes now check the stored status
and last reply in the update, and a missing row returns `{:error, :gone}`.

Five regression tests in `test/integration/console_agent_test.exs` cover
these cases, including a late failure and a lease held by another node.

### IMPROVEMENT - HIGH — The nginx examples left a forwarded header unchecked

PhoenixKit gives a trusted proxy's `X-Forwarded-Host` precedence over `Host`.
The original examples set only `Host` and the forwarded scheme for OAuth.
The README and [OAuth guide](../../../guides/oauth-and-magic-link-setup.md#reverse-proxy-configuration)
now set `proxy_set_header X-Forwarded-Host $host;` and advise accepting only
the site's public hostnames. Existing deployments need to update nginx
themselves. The examples were checked in generated HTML, without a live
nginx deployment.

### IMPROVEMENT - MEDIUM — Console translations were present but empty

The Gettext extraction check passed with 82 blank Console messages in each
of nine translated locales. Filled all 738 entries and checked placeholders
for all 161 new singular messages in each locale. Added
`test/phoenix_kit_web/live/settings/console_translations_test.exs` to check
the Console page against the template and every translated catalogue.

## Release documentation

The release notes now cover Console enrollment, the deprecated
`PhoenixKit.Console` delegates, the migration steps and OAuth upgrade behavior.
Commit `d1605ad4d` fixed broken HexDocs references, including the changelog
link, callback links and references to removed functions. ExDoc still warns
about references to hidden functions and filtered modules.

## Verification

| Check | Result |
|---|---|
| Full PostgreSQL run, seed `608469`, eight cases | 102 doctests, 19,453 tests, four failures, 34 skipped, one excluded because the role lacked `CREATEROLE` |
| `mix test --failed --max-cases 1 --seed 608469` | All four passed. Two queries had timed out and two tests had timed out loading modules. |
| Focused reruns | 224 tests passed in isolation. A later 143-test run passed, including OAuth, Console, translations, V240, V241 and named-schema migrations. |
| `mix precommit` | Passed, including 1,568 JavaScript tests |
| `mix prerelease` | Passed production compilation, quality checks, audits, docs and local Hex build. All seven release checks passed, including the 107-file migration chain and package contents. The task removed the tarball. |
