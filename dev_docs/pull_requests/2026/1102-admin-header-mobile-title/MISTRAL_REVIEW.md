# PR #1102 — Admin header on a phone: whole page title on two small lines, logo links to the parent page

**Author:** mdon · **State:** merged at `deab50ca2` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD)

**Verdict:** the PR's behavior is well pinned (19 phone-header tests: parent selection,
patch-wins-over-path, crumb visibility with/without logo/drawer, the switcher crumb, the
title's `max-sm:` classes; above `sm` nothing changes; no-logo sites keep the old trail).
Two nitpicks recorded, not fixed — both were left as-is by the earlier review too.

## Findings (recorded, not fixed)

### 1. NITPICK — `linked_elsewhere?/2` compares paths as literal strings
- **Where:** `lib/phoenix_kit_web/components/layout_wrapper.ex`
- A crumb written with a query string, a trailing slash, or a locale-prefix difference is
  not recognised as the current page, so the phone logo links to the page itself (tapping
  it reloads/re-patches the same page). The test pins only exact string equality.

### 2. NITPICK — the phone logo link is not gated on admin rights
- **Where:** `lib/phoenix_kit_web/components/layout_wrapper.ex` (the logo link, computed
  from `page_section`/`page_crumbs`)
- A visitor with **no admin drawer** (`show_admin_nav == false`) still gets the logo as a
  link, pointing at the nearest linked crumb — an admin path the admin-area gate will
  bounce them from. The PR kept the "…" home link for exactly these visitors
  (`phone_logo_nav?`), but the logo link itself was not given the same treatment. Only
  bites if a no-rights visitor reaches a page that sets linked crumbs; the suite covers
  the no-drawer visitor only with no crumbs (logo href `/`).
