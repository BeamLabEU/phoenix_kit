# PR #1124: email and SES (part of the split of #1118)

- Author: mdon
- Reviewed: 2026-12-27, merged onto `main` at `6d52d17d3` in a scratch worktree
- Head: `37c3d2b2a`

Verdict: sound. Two small things fixed.

## Findings of the #1118 review that belong here

- **M5** (the 60-second SMTP limit can send the same mail several times): fixed in core. The notification channel gives up on `{:delivery_exception, _}` with the new `{:dropped, _}` result, and the welcome worker does not retry it. The two sibling packages are fixed in open pull requests, read here but not merged:
  - `phoenix_kit_emails#65`: `SendJob` cancels on `{:delivery_exception, _}`.
  - `phoenix_kit_newsletters#47`: `DeliveryWorker` cancels, counts no bounce, and keeps the row out of a resend.

  **A third package has the same problem ** (missed by the #1118 review and by this PR): `phoenix_kit_ecommerce`, `workers/order_email_worker.ex` (`max_attempts: 10`). `OrderEmails.deliver_template/6` hands every `{:error, reason}` back to Oban, so an order email behind a slow relay can go out up to 10 times. It must stop on `{:delivery_exception, _}` and mark the email as sent, as the other two do. `phoenix_kit_ecommerce#140` (open) does not cover it. FIXED on that package's `main` in `68a3c08` (2026-12-27), not published yet.

  **Release order: all three packages must be published before, or together with, the core release that carries this PR.** Inbox, bookings, customer support, the templates editor and the guest-account mail of ecommerce do not send again on an error.

- **L4** (raw delivery error in the magic-link log): fixed with `Mailer.describe_delivery_error/1`.
- **L10** (false "needs an API client"): fixed.

## IMPROVEMENT - MEDIUM

### The page that chooses the site's mail route did not say who changed it (FIXED)

#1123 made the settings pages pass the actor to the settings history. `Live.Settings.EmailSending` still wrote the sender, the default integration, the dev mailbox, the welcome email and the accent colour without one. All of them now pass it. Test: `email_sending_test.exs`, "the settings history names who changed the site's mail route".

## NITPICK

- The comment that explains `loggable_sender?/1` stood above `default_sender?/1`. FIXED.

## To know before the release

- The SMTP limit covers the whole send, upload included. A large attachment over a slow relay that needs more than 60 seconds is now cut off and reported as "may have gone out". `config :phoenix_kit, :smtp_send_timeout` raises it. It belongs in the CHANGELOG.
- The new-login alert and the magic-link email are now sent from a task. A host whose own tests assert these emails needs `config :phoenix_kit, :login_alert_mail, :inline` and `config :phoenix_kit, :magic_link_mail, :inline` in `config/test.exs`. The CHANGELOG should say so.

## Checked and found sound

- A raise before the hand-over reads as `{:not_sent, _}` (retried), after it as `{:delivery_exception, _}` (not retried).
- A connection chosen for one send no longer goes out through the default one from a queue; `deliver_email/2` drops a caller's `:integration_uuid`.
- The default integration must be a site connection, both in the form and when sending.
- The magic-link page answers after the same minimum time for a known and an unknown address.
- `update_mode` is lifted in the doctor's Email check only for its own reads; the checks run one after another.

## Checks

647 tests and 4 doctests of the mail, notification, magic-link and settings files: 0 failures. Compile with warnings as errors, format, credo and dialyzer pass. Catalogues: 21 texts carried per language, 0 empty, 0 fuzzy. The full suite runs once, on all the split PRs together.
