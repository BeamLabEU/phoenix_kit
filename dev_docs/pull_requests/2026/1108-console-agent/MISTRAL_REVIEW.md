# PR #1108 — Add PhoenixKit Console: the site side (linking, signed check-ins, shared items, live view)

**Author:** mdon · **State:** merged at `b44bad10c` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** no new bugs found. Signature verification, replay protection (single-use
nonce via `Backend.hit` + chain-token conditional write), expiry, linking authorization
(`:other_user` binding, single-use `claim_state`), wake-endpoint rate-limit-before-lookup,
SecurityGate on mount **and** every event, items declared-keys-only, and the live-socket
lease/fence all verified holding at HEAD. Previously documented items verified **fixed**:
the gettext gap (all 95 msgids present) and the link-deleted-mid-action raise
(`transition/2` is a conditional `update_all` keyed on uuid+status+last_reply_status
answering `{:error, :gone}`, rendered by `error_text(:gone)`); the wake_path locale and
Resume `replace:` fixes hold.

## Findings (all previously documented and accepted; still present)

### 1. IMPROVEMENT - MEDIUM (accepted risk) — `normalize_console_url/1` accepts any https host
- **Where:** `lib/phoenix_kit/console_agent.ex`
- Any `https` host is accepted, including internal IPs/hostnames; only plain `http` is
  restricted to loopback. The site then signs check-in/unlink/shared-item payloads with
  its private key and POSTs them to that origin — a mistyped or malicious admin entry
  directs signed site data at an internal address (SSRF-shaped). Admin-only input,
  https-only; accepted in the earlier review.

### 2. NITPICK (accepted) — `forget/2` tells the console only for active/paused links
An `awaiting_confirmation`/`enrolling` link is deleted with no notice, leaving a pending
enrolment on the console side until it expires.

### 3. NITPICK (accepted) — "Confirm" and "Check now" run the full signed exchange synchronously
`CheckInWorker.run_now/1` / `confirm_linking` → `first_check_in` run inside the LiveView
process; a slow console blocks that LiveView for the HTTP timeout.
