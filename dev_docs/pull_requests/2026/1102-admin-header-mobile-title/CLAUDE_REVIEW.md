# PR #1102 — Admin header on a phone: whole page title on two small lines, logo links to the parent page

**Author:** timujinne · **State:** open, merged locally as `deab50ca2` (PR head `88d532e58`, two commits) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** correct and contained. Above `sm` nothing changes, and a site with no logo keeps its
old phone trail. No findings that need a change.

## What was checked and holds

- **The parent link.** `logo_link_attrs/6` walks `page_section` (only with a path) and
  `page_crumbs` from the end, and takes the first one that links somewhere other than
  `current_path`. `patch` wins over `path`, as in the crumbs themselves. With no `page_title` or
  no linked parent, it links to `home_path`, the same target as the "…" link. The parent's label
  becomes the link's `title` and `aria-label`; with no parent, the image's `alt` (the project
  title) names it.
- **What stays reachable on a phone.**
  - With a logo, the last crumb hides unless it carries a `:switcher`. The settings pages put
    one on the level under Settings (`SettingsSections.with_switcher/1`), so their ▾ stays.
  - The "…" and the first "/" hide only when the visitor has the admin drawer
    (`phone_logo_nav?`). Without the drawer, "…" is their only link home.
  - Without a logo, the trail is exactly as before.
- **One settings read, one router probe.** `auth_logo_url/0` and `locale_aware_home_path/2` each
  run once per render and feed both the old and the new assigns (`logo?`, `phone_logo_nav?`,
  `logo_link`).
- **The title's classes.** `truncate` sets `white-space: nowrap`. In Tailwind 4,
  `max-sm:whitespace-normal` and `max-sm:line-clamp-2` come later in the stylesheet, so they win
  below `sm`. The bar is a fixed `h-16`, so the second line moves nothing.
- **The fixture diff.** It is only the new ids, the title's `max-sm:` classes and a new CSRF
  token, which is random on every regeneration.
- **Tests.** The 19 new tests in `layout_wrapper_admin_header_test.exs` are database-free and
  cover the parent selection, the visibility classes with and without a logo or drawer, and the
  switcher crumb. They pass on the merged tree.

## Findings

### NITPICK — The "skip the current page" check compares strings as written

`linked_elsewhere?/2` compares a crumb's target with `current_path`, literally. A crumb written
with a query string, or a path that differs only by a trailing slash, is not recognised as the
current page, so the logo links to it and the page reloads itself. That is harmless and rare
(crumbs are built with `Routes.path/1`, like `current_path`), so it is left as is.

### NITPICK — The parent's name is not visible on a phone

This is the PR's own stated trade-off: the logo's `title` and `aria-label` carry it. It is
recorded here so nobody "fixes" it back without the width argument.
