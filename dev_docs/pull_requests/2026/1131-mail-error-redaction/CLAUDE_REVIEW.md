# PR #1131: Fix credentials leaking through mail delivery errors; readable test-send failure

- **Author:** timujinne
- **Reviewed at:** `46695ee1e`, 2026-12-28
- **Verdict:** good to merge. No blocking finding in the PR itself. The same leak existed in the
  connection checks next to it and was fixed after the review.

## What was checked

- `Mailer.Redaction` was given 26 reason shapes holding a dummy secret: refused headers (as a term and
  in words), stack traces and exits with call arguments, inspected and twice-inspected terms, JSON,
  URLs, headers, charlists, nested config, exceptions that carry a term. One got through: a
  three-element tuple `{:header, "api-key", secret}`, a shape no known library returns.
- 13 repetitive inputs of up to 10 000 bytes, chosen to make the patterns backtrack: 4 ms at most.
- Every caller of the mail functions in `lib/` was read. The ones that do not go through the redaction
  either log the exception's module only or have no mail error in hand.
- What is retried and what is dropped is unchanged: the notification and welcome-email jobs match on
  the tag of the reason before it is redacted.

## Findings

### BUG - HIGH: connection checks log the credential they test (fixed)

Not introduced by this PR, but the same leak from the same cause: Test Connection takes the same
credentials. The Telegram and `Probe` leaks were reproduced by tests before the fix; the others were
found by reading.

- `Validators.telegram/1` logged the client's error whole. A bot token with a trailing line break is
  refused as `{:invalid_request_target, "/bot<token>\n/getMe"}`, so the token was written to the log.
  The Bedrock check logged its error the same way. Both now use `request_failure/2`, as the newer
  checks in that file do, which logs the kind of failure only.
- `Probe.run/2` logged the crash reason of a check, whose stack trace can hold the arguments of the
  failed call, the SMTP password included. The VM's own report of the crash printed them a second
  time. The check now ends with an exit instead of an uncaught error, so only the redacted line of
  `Probe` is written.
- The SMTP, SES and object storage checks logged a caught error or exit raw, and the fallback
  "Invalid SMTP settings" text showed the raw reason on the page. They go through
  `Mailer.describe_delivery_error/1`.

Tests: `test/phoenix_kit/integrations/connection_check_redaction_test.exs`. The Bedrock change has no
test of its own: its address is fixed, so the refusal cannot be produced without the network.

### IMPROVEMENT - MEDIUM: `phoenix_kit_emails` still writes raw reasons (open, other package)

`Emails.SendJob` logs `inspect(reason)`, stores it in the email log row and returns it to Oban, and
`Interceptor.extract_error_message/1` inspects unknown errors. A host with that package keeps the leak
for queued mail. It can call `PhoenixKit.Mailer.describe_delivery_error/1`, which exists in 3.14.1 and
hides credentials from the next core release on.

### NITPICK: harmless words can be hidden (left)

`Invalid token: expired` is shown as `Invalid token: [FILTERED]`. Hiding too much is the right side to
err on here.

## Gate

Two runs of the affected tests: 846 on the PR as sent, and 2704 (+ 8 doctests) with the fixes, 0
failures. Format, Credo, Dialyzer, the gettext check and 1716 JavaScript tests pass.

## Not checked

The full `mix test` was not run; the author's run is in the PR description.

No live send through a real provider, and not opened in a browser (the author's reviewer did that with
local mail servers). The translations were checked for completeness, not for wording.
