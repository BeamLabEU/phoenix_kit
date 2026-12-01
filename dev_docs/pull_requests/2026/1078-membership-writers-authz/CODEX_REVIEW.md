# PR #1078 — organization membership writes

Reviewed `042cc0712` against `main` at `9613c2942`. The PR adds session authorization to membership controls and checks the inviter, invitee and organization when accepting a member invitation.

## Findings fixed

- **BUG - HIGH** — Member acceptance wrote the permanent invite-only admission mark before entering its transaction. A cancellation or a change to the organization could then prevent acceptance while leaving the person admitted. Acceptance now records admission after checking the locked rows, in the same transaction as the membership and invitation status.
- **BUG - MEDIUM** — Member decline and trusted cancellation checked the pending status before locking the invitation. Either could wait for acceptance, then overwrite the accepted status while the membership remained in effect. Both now decide under lock. PostgreSQL concurrency tests cover both commit orders for each operation and check the resulting membership, admission or invitation status.
- **BUG - MEDIUM** — Invitation creation released the browser authorization locks before inserting the invitation and accepted a second administrator as the recorded inviter. Creation now checks that the session and inviter identify the same person, locks the organization and writes the invitation in that transaction. Email delivery follows the commit.
- **BUG - MEDIUM** — Submitting an empty or unavailable member selection could raise from the admin form's user lookup. The event now resolves the selected person from the available members and returns a flash message when the selection is missing.

## Verification

The seven changed test files passed 218 tests on a dedicated PostgreSQL database. Seven adjacent files covering manager invitations, organization links and the admin people panels passed another 141 tests. The complete ExUnit suite was outside this verification run.

`mix precommit` passed, including warnings-as-errors compilation, test compilation, formatting, strict Credo, Dialyzer and all 1,067 JavaScript tests.
