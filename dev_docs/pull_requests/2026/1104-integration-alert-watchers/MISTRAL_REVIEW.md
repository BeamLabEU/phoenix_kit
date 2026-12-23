# PR #1104 — Tell the integration watchers when a connection stops working

**Author:** mdon · **State:** merged at `276bcd847` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the watcher cycle is sound and verified clean at HEAD: claim under
`ConnectionLock` requires `status == "error"`, `auth_type == "oauth2"`, `untold?` and
`same_credentials?`; the stamp is given back only if still that stamp; cleared on refresh
success, successful Test, re-connect, disconnect; personal (user-owned) connections never
reach the watchers (`resolve_uuid` defaults `:system`, owner mismatch fails closed);
failure logs carry the class only; activity metadata is status-only. `Watchers.put/2`
validates uuids, dedupes, writes through the history+announce machinery; `remove/1` runs
under the setting's row lock; deleted users are removed post-transaction, guarded.

## Earlier findings — status at HEAD

- Watcher who lost `integrations_system` still told — **fixed** (`chosen_recipients/0` +
  test).
- Two tests broken by #1103 — **fixed** (`DeadChannel` exit-once `key/0`).
- Every user sees "Connections stopped working" — **fixed by a later commit**: the core
  type now carries `preference_permission: "integrations_system"` and `Types.shown/1`
  filters on `Scope.has_module_access?/2`, pinned by `types_test.exs`.
- `assign_watchers` DB reads in mount; link stored as real path — **still present**,
  reviewed nitpicks, left as before.

## New finding (recorded, not fixed)

### NITPICK — `save_alert_watchers` changes state without a per-event rights re-check
- **Where:** `lib/phoenix_kit_web/live/settings/integrations.ex` (also `disconnect`,
  `remove_connection`, `validate_connection`, `save_personal_providers`)
- The sibling page added a per-event gate precisely for this ("a right taken away
  mid-session changes nothing"). Mitigation exists: the mount gate maps the view to
  `integrations_system`, and permission revocation broadcasts a scope refresh which
  evicts — so the residual gap is only the revocation→eviction race window. The
  forged-params side **is** handled (candidates re-read at event time, uuid shape in
  `Watchers.put/2`). Consistency nitpick, not a hole; recorded for the owner.
