# PR #1105 — Edit pages named by their record, one-variant language names, in-app confirmations, site-zone date/time inputs and opening accordions

**Author:** mdon · **State:** merged at `92079fb36` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, which includes the later fixes recorded in `CLAUDE_REVIEW.md`)

**Verdict:** the cross-cutting mechanics are sound and verified clean at HEAD: the
`ADMIN_HOOKS` registry matches the admin bundle 44/44 in both directions, every
`phx-change` form carries an id, one-variant language names all route through
`Languages.display_name/2` / `dedupe_names/1`, the confirm system's two-step logic holds
against `phoenix_html.js` (40+ pinning tests), the JS `wallToUtc` agrees with
`TimeZone.from_wall/2` on both DST edges, and the `page_heading` plumbing conforms on the
pages that set it in `handle_params/3`. The earlier review's "Revoke all first",
"host `data-confirm` asks twice" and "missing language code raises" items are all
compliant now. This round found three live defects of the same morphdom/zone family,
all fixed.

## Findings

### 1. BUG - MEDIUM — the "Folder layout" `<details>` slammed shut on every patch (fixed)
- **Where:** `lib/modules/storage/web/profiles_component.ex` (the `<details>` around
  "Folder layout for new files")
- **Problem:** the raw `<details>` had no `phx-mounted={JS.ignore_attributes(["open"])}`.
  `handle_event("dirty")` assigns `:layout`, the select inside renders
  `selected={n == levels}`, so changing **Folder levels** put the details subtree in the
  patch diff and morphdom stripped the client-only `open` attribute — the section closed
  itself mid-edit, and every reconnect replay closed it too. Every other `<details>` in
  the kit carries the ignore (`core/accordion.ex`, `activity_list.ex`,
  `integrations_ui.ex`, `operation_preview.ex`, `ses_provision.ex`,
  `languages.html.heex`); this one did not.
- **Fix applied:** `phx-mounted={JS.ignore_attributes(["open"])}` on the details (plus the
  `Phoenix.LiveView.JS` alias).

### 2. BUG - LOW — the account-menu language `<details>` lost its open state on chrome patches (fixed)
- **Where:** `lib/phoenix_kit_web/components/account_menu.ex` (the `<details>` inside
  `<pk-session-languages>`)
- **Problem:** same mechanism — no ignore, and the file had no `ignore_attributes` at all.
  The custom element re-opens the panel on hover-preview only, so a click-pinned open
  section was dropped the next time a chrome assign changed (theme toggle, notification
  count, presence) and the diff reached the menu.
- **Fix applied:** the same `phx-mounted` ignore (plus the alias).

### 3. BUG - MEDIUM (edge trigger) — the maintenance window bypassed `TimeZone.usable/1`: shown as UTC, refused on save (fixed)
- **Where:** `lib/phoenix_kit_web/live/settings/website_access.ex` (the `:site_zone`
  assign)
- **Problem:** the page assigned the raw `Settings.get_setting_cached("time_zone", "0")`
  while every other consumer goes through `UtilsDate.site_time_zone/0`, which maps an
  unusable stored value to `"0"` so *shown and parsed agree*. With an unusable stored
  zone (possible because `update_setting/2` does not validate — the exact scenario the
  PR's own datetime-input test says must read as UTC "on both sides"), the admin saw a
  valid UTC time in the field but **could not save the maintenance window at all**:
  display no-opped to the UTC clock while `parse_datetime_local` → `TimeZone.from_wall/2`
  answered `:error`, and the flash blamed the date format. The zone label rendered the
  raw value too.
- **Fix applied:** the assign now uses `DateUtils.site_time_zone()`; display, parse and
  the label all read the same usable zone. Existing website-access tests pass unchanged.

### 4. IMPROVEMENT (fragility, recorded not fixed) — `page_heading` set in `mount/3` only on two edit pages
- **Where:** `lib/phoenix_kit_web/users/user_form.ex`,
  `lib/modules/storage/web/dimension_form.ex`
- **Problem:** both call `PageHeading.assign_edit/3` from `mount/3` and define no
  `handle_params/3`; core's reset hook clears `page_heading` on every `handle_params`
  after the first. Today neither page patches (saves navigate away), so the heading
  survives — but a single future patch-link silently reverts the header to
  "Edit \<name\>" and drops the record link, with no error, and host modules copying
  these pages as examples inherit the trap. The guide says to set them in
  `handle_params/3`.
- **Why not fixed:** moving the assign into a new `handle_params/3` on both pages is a
  behavior change to two edit flows that this review should not slip in beside the
  morphdom fixes; recorded for the next touch of either page.

### 5. NITPICK (recorded) — `integration_form.ex` `connection_label/1` builds `"#{service} · #{name}"`
The tab reads "Edit Telegram · My Bot". The "·" joins the service and the connection
name (the list's label), not page levels, so it is defensible — but it is a second
separator shape inside `page_title`, where the header-trail guide's rule 1 bans titles
carrying their own trail.
