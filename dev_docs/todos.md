# TODOs

Workspace-tracked items not ready for inline `# TODO` in `lib/`.

## Component test coverage for `phoenix_kit_web/components/core/`

Partial coverage exists in `test/phoenix_kit_web/components/core/`. Remaining gaps:

- `<.draggable_list>` — three branches need rendered-HTML asserts: (a) `:draggable=false` → no SortableJS hook, no `cursor-grab`; (b) `draggable, sortable_handle=nil` → hook + full-item `cursor-grab`; (c) `draggable, sortable_handle=".pk-drag-handle"` → hook + `data-sortable-handle` set, **no** `cursor-grab` on the item wrapper (caller's responsibility).
- `<.table_default>` card-view branch — pin `phx-hook="SortableGrid"`, `data-sortable-*`, `data-id`, `class="sortable-item"`, drag-handle footer.
- `<.input>`, `<.select>`, `<.textarea>` — inline error rendering, daisyUI variant classes, FormField vs raw `name=`/`value=` dispatch.
- `<.flash>` if complexity has grown.

## Signed file-URL hardening (`modules/storage`)

In `lib/modules/storage/services/url_signer.ex` (the upload and `/info`
authorization gaps were closed in `lib/phoenix_kit_web/controllers/{upload,file}_controller.ex`):

- **Token is 16-bit** — first 4 hex chars of an MD5, ~65k space, brute-forceable. Widen it (consider HMAC over MD5).
- **Tokens never expire**, yet the 401 says *"Invalid or expired token."* Add real expiry or fix the message.
- **Fails open on a nil `secret_key_base`** — the token degrades to a predictable no-secret hash. Fail closed.

Low urgency (current use is public post images), but don't rely on the "capability URL" framing for sensitive files.

## Image probes outside the job's limits (`modules/storage`)

`ProcessFileJob.warm_probes/2` (`lib/modules/storage/workers/process_file_job.ex`)
starts four `Task.start` processes per file, unlinked and unsupervised. From the
2026-11-15 pre-release review, not fixed:

- They outlive the job: when the job returns early (first probe fails, cancelled,
  timed out) the temp file and the `ProbeCache` table are removed while up to four
  ImageMagick decodes still run.
- They are outside the `file_processing` queue's concurrency: a burst of uploads
  runs four extra full decodes per file.
- A process waiting on a `:running` key whose claimer was killed polls for the
  30 s `@wait_ms` before redoing the work.

Wanted: tasks owned by the job (`Task.Supervisor.async_stream_nolink` or
`Task.async` awaited before the temp file goes), or no warm-up at all if the
measured gain is small.

## Notification type registry: rebuild cost and disabled-module policy (from the 3.15.0 Vibe review)

Two findings that interact, so they want one design decision rather than two patches:

- **The registry is rebuilt on every lookup.** `Types.list/0`, `active/0`, `shown/0`,
  `key_for_action/1`, `channel_default/2` and `Channels.shown/0` each rebuild the whole
  registry, running every module's `notification_types/0` (and `enabled?/0`) each time —
  several times per notification and per inbox row. A host callback that reads the DB turns
  every notification into a query storm. Wanted: a cached build with a stated invalidation
  policy (module register/unregister, enable/disable, settings change).
- **A disabled module's types still route on the immediate path.** `Routing` resolves
  actions and channel defaults over `Types.list/0` (every module, enabled or not — deliberate
  for preference survival), while the digest path gates on `Types.active/0`
  (`DigestWorker`/`DigestDeliveryWorker`) and `Channels.target?/3` drops a disabled module's
  channel. So with a module disabled, its actions still logged by host code or an in-flight
  job keep sending immediately but never digest. Wanted: one policy for both paths, decided
  together with the cache above (gating routing on active types costs a registry read per
  call unless the build is cached).

## Standalone delivery and digest cadences (from the 3.15.0 Vibe review)

`Notifications.enqueue_standalone_delivery/4` delivers immediately whatever the channel's
cadence, unlike `enqueue_immediate_delivery/2`, which filters on
`ChannelConfig.immediate?/2`. Filtering it too would be wrong for the self-action entries
(a new sign-in, a passkey change) that are the standalone path's main caller:
`DigestWorker.count_events/5` excludes self-actions, so a digest-cadence security notice
would then never be delivered at all. The real gap is the settings UI offering a cadence for
types whose actions can never be digested. Wanted: a product decision — hide the cadence
choice for such types, or teach the digest sweep to count them.

## Impersonation policy for notification preference writes (from the 3.15.0 Vibe review)

Three surfaces, three policies for the same class of write while a session is borrowed:
the My Settings matrix (`Live.Notifications.Settings`) has no impersonation check at all,
`PushNotificationsCard` refuses every event unless `impersonated == false`, and
`TelegramNotificationsCard` refuses only `connect` (its `save_types` goes through).
Sibling components (`PendingApprovals`, `ConnectedApps`) fail closed. Wanted: one policy,
applied to all three.
