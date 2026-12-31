# PR #1172: Update dependencies

**Author:** mdon (Max Don) · **State at review:** open, no conflicts with `main` · **Head:** `d4f61a88d` on `2bcdd1ad1` · **Reviewed:** 2026-12-31

## Verdict

Good to merge. No bugs found and nothing to fix in the PR. One line of the unreleased CHANGELOG has to follow it (below).

## What it does

Widens `bcrypt_elixir` from `~> 3.0` to `~> 3.0 or ~> 4.0` and moves the lock: `bcrypt_elixir` 4.0.0 (drops `comeonin`), `hackney` 4.15.2, `h2` 0.22.0, `quic` 3.6.1, `webtransport` 0.5.18, `swoosh` 1.32.1, `sourceror` 1.13.4.

## What was checked

- **bcrypt 4.0.0.** Compared the two packages: `c_src/` is identical, and `lib/bcrypt.ex` drops `use Comeonin` and defines `no_user_verify/1` itself. Core calls only `hash_pwd_salt`, `verify_pass` and `no_user_verify`; nothing in the repository names a Comeonin helper.
- **Existing passwords.** Hashes made by the real 3.3.2 build verify under 4.0.0 for an ASCII, a non-ASCII, a 72-byte and an empty password. A wrong password is refused (past 72 bytes bcrypt ignores the rest, in both versions).
- **The widened requirement.** A scratch host with `{:bcrypt_elixir, "~> 3.0"}` resolves to 3.3.2 and one with `~> 4.0` to 4.0.0, so widening was the right choice over a `~> 4.0` floor.
- **hackney 4.15.2.** Its one behaviour change is that HTTP/3 and WebTransport over HTTP/3 ignore packets from an address other than the one connected to. hackney's default protocols are `[http2, http1]` and core never enables `http3`, so core does not reach it. `h2` 0.22.0 only adds opt-in server options.
- **swoosh 1.32.1.** Error answers of the Gmail, Mailjet, SMTP2GO and SocketLabs adapters are decoded safely when the body is not the expected JSON; Resend accepts a list in `reply_to`; the preview fixes inline images.

## Findings

### NITPICK: the unreleased 3.15.0 CHANGELOG entry will name old versions

The 3.15.0 entry (uncommitted in the shared checkout at the time of this review) lists `hackney` `4.15.1` under routine lock updates and does not mention `bcrypt_elixir`. If this PR is merged before the release, that line should say `4.15.2`, and the entry should say that `bcrypt_elixir` 4.x is now accepted. Not changed here: the CHANGELOG belongs to the release commit.

## Verification

Run on the PR head in a separate worktree, with its own dependencies:

- `compile --warnings-as-errors` in dev and test, `deps.get --check-locked`, `deps.unlock --check-unused`: pass
- `deps.audit`, `hex.audit`: nothing reported
- `format --check-formatted`, `credo --strict`, `dialyzer`: pass
- `test.js`: 1791 passed
- Full Elixir suite, which the PR had not run, on fresh PostgreSQL databases in four partitions: 20,776 tests and 134 doctests, 0 failures, 34 skipped, 2 excluded
