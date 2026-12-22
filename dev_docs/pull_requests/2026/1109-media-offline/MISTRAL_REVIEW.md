# PR #1109 — Add Media offline: Go offline in the account menu, the page keeps working with no connection

**Author:** mdon · **State:** merged at `f7b47ac2b` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** no new high-severity bugs. Verified holding at HEAD: per-account packs/keys,
system-managed exclusion + `servable_file` refusal, private time-window tokens, viewer
scoping in every listing and in `open_folder`, managed-library read-only, shapes-PUT
server re-check with revision conflict under `pg_advisory_xact_lock`, CSRF on PUT, the
controller fail-closed + `no-store`, the SVG `<link>` fix (case check on `tagName` before
any `rel` read), hook registration (`MediaOffline` in `ADMIN_HOOKS` with stubs and the
admin-file definition), unique form ids, `offline_folder_start` reading the server-side
assign, and no server-side object deletes added by the PR (pack removal is client Cache
Storage only). One checked-and-dismissed: `drawings/2` mints offline keys without the
per-file `can_annotate` check — shapes are viewer-visible anyway and the PUT re-checks
`annotation_row_writable?`, so no write path opens.

## Findings

### 1. IMPROVEMENT - MEDIUM (recorded, not fixed) — N+1 queries in the offline manifest
- **Where:** `lib/modules/storage/offline_folders.ex` (`drawings/2`,
  `visible_subfolders/3`, `pack_folders/4`, `tally/4`)
- `drawings/2` calls `MediaCanvasViewer.offline_shapes(file.uuid)` per picture →
  `Annotations.list_for_file_with_previews/1` per file — up to `max_files()` (default
  300) queries per manifest request; `visible_subfolders/3` and `pack_folders/4` call
  `Storage.viewer_can_see_folder?/3` per subfolder; `tally/4` mints signed URLs via
  `entries/1` just to sum bytes, run twice per `summary/2`. Bounded by the cap, but
  opening the dialog / downloading a large folder costs hundreds of round trips. A
  batching refactor, recorded for the owner.

### 2. NITPICK (recorded, not fixed — documented design) — the UI gate fails open for a signed-out visitor
- **Where:** `lib/phoenix_kit/offline.ex` (`allowed?/1`) → `offline_folders.ex` →
  `media_browser.ex` (`assign_offline_folders/1`)
- Under the default `":all"` roles, `allowed?(nil)` is `true` (the `:all` branch skips
  the authentication check — its own doc says "everyone when `allowed_roles/0` is `:all`
  (a signed-out visitor too)"), so a signed-out visitor gets `@offline_folders = true`
  and the browser renders the offline marker, provider span and the MediaOffline hook
  div — an **admin-bundle** hook — on any public page embedding a non-picker
  MediaBrowser. Every server call fails closed (nil clause → 404; controller → 401), so
  it is dead UI that errors on click and pulls the admin bundle onto public pages. The
  data layer is fail-closed; only the UI gate fails open. All in-repo embeddings are
  authenticated, so exposure needs a host embedding the browser publicly.
- **Why not changed:** the signed-out inclusion under `:all` is explicit, documented
  design; whether the *browser UI* should render for a signed-out viewer (and whether
  the server should then serve them) is the owner's call, not a review-time patch.

### 3. NITPICK (accepted, still present) — worker identity is site-level; every logout click is held for the wipe handshake
The identity is learned from the `x-pk-user` header on HTML responses rather than per
person, and every logout click waits for the wipe handshake.
