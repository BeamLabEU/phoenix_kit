# The admin header trail

Every admin page renders through `PhoenixKitWeb.Components.LayoutWrapper.app_layout`,
and its header bar draws one breadcrumb:

    Project · Admin Panel / page_section / crumb / crumb / page_title · page_subtitle

The bar owns the separators, the truncation on narrow screens, the ▾
switchers and the toolbar. The trail drops from the left on a narrow screen.
Below `sm`, on a site with a logo, the crumbs give way so the title can take
two lines, and the logo links to the nearest crumb that has a link (the last
crumb stays only when it carries a switcher; the "…" link stays when the page
has no admin drawer). On a site without a logo the last crumb and the "…"
stay. A page only says *where it is*, through four assigns (and, on an edit
page, a fifth: `page_heading`):

| Assign | What it is | Example |
|---|---|---|
| `page_section`, `page_section_path` | The module — its admin tab label, linking to its landing page | `CRM` → `/admin/crm` |
| `page_crumbs` | Every level between the module and this page, top down: list pages, parent records | `[%{label: "Contacts", path: …}, %{label: "Jaan Mets", path: …}]` |
| `page_title` | This page, and only this page. Also the browser tab's title | `Jaan Mets`, `Contacts`, `New contact`, `Edit Jaan Mets` |
| `page_heading`, `page_heading_path` | Optional. What the bar shows in place of `page_title` when the two differ — an edit page's record name — and the page that name links to | `Jaan Mets` → `/admin/crm/contacts/:uuid` |
| `page_subtitle` | One optional sentence. Rendered only when the `show_page_descriptions` setting is on (Settings → General; off by default) | `Everyone on staff, linked to their user.` |

## The rules

1. **The title never carries a trail.** Not `"CRM — Contacts"`, not
   `"Catalogue - Edit item"`, not `"Entities / Tests"`. The bar draws the
   separators; a title with its own is a second, differently-shaped trail.
   `page_title` also feeds the browser tab, where the module prefix is
   equally noise (`default_tab_title` handles the suffix).
2. **The section is the module.** Its label is the admin tab's label; its
   path is the module's landing page. A settings page under
   `/admin/settings/<module>` uses `Settings` → `/admin/settings` instead —
   it lives in Settings, not in the module. Nothing else goes there: not
   `Modules`, not `Admin`, not a parent record (that is a crumb).
3. **The trail is complete.** From the module down to the page, every level
   a person could go back to is a crumb, in order. A page must not lose a
   level its parent page shows: if the catalogue page shows
   `Catalogues / Kitchen / Doors`, the item page under it shows
   `Catalogues / Kitchen / Doors / <item>`. Its edit page shows the same
   trail, with the item's name standing for the page (see "Edit pages").
4. **Crumbs link.** `path` for another LiveView, `patch` for a drill inside
   the same one. A crumb with neither renders as text — only for a level
   that has no page of its own.
5. **The landing page has no section.** `Admin Panel / CRM` — the module is
   the title there. Its sub-pages carry it as the section.
6. **A description is a description**, not a second title and not the trail:
   one sentence, stated once. Under the setting it appears after the title
   in the bar and under the in-page `admin_page_header` title; with the
   setting off (the default) neither shows, so a page must not rely on it
   to say what it is.

## The shapes, by page type

| Page | `page_section` | `page_crumbs` | `page_title` |
|---|---|---|---|
| Module landing (`/admin/crm`) | — | `[]` | `CRM` |
| List under the module (`/admin/crm/contacts`) | `CRM` | `[]` | `Contacts` |
| Record (`/admin/crm/contacts/:uuid`) | `CRM` | `[Contacts]` | the record's name |
| Record's sub-page (`…/:uuid/members`) | `CRM` | `[Contacts, <record>]` | `Members` |
| New (`/admin/crm/contacts/new`) | `CRM` | `[Contacts]` | `New contact` |
| Edit (`…/:uuid/edit`) | `CRM` | `[Contacts]` — up to the list, no record crumb | `Edit <record>` (the tab), with `page_heading` = `<record>` (the bar). See "Edit pages" |
| Nested record (`/admin/catalogue/:c/…/items/:i`) | `Catalogues` | `[<catalogue>, <category>, …]` | the item's name |
| Module settings (`/admin/settings/crm`) | `Settings` | `[]` | `CRM` |
| A page under a settings section (`/admin/settings/crm/stages/new`) | `Settings` | `[CRM, …]` | `New stage` |
| Settings overview (`/admin/settings`) | — | `[]` | `Settings` |

A module whose landing page is itself a list (`/admin/posts` is the posts
list) treats it as the landing page: title `Posts`, no section; the pages
under it carry `Posts` as the section.

## Edit pages: the record's name is the title

An edit page's bar reads `CRM / Contacts / Jaan Mets`: the record's name, no
"Edit" word and no record crumb before it. Its browser tab reads
`Edit Jaan Mets`, because people keep the public page and its editor open side
by side and the tab is how they tell them apart. URLs do not change.

    page_section: "CRM"                       # unchanged
    page_crumbs:  [Contacts]                  # up to the list; no record crumb
    page_title:   gettext("Edit %{name}", name: name)   # the tab
    page_heading: name                        # the bar
    page_heading_path: <the record's page>    # only if it has one

- **A blank name** (`nil`, `""`, only spaces) falls back to the module's
  untitled wording — `gettext("Untitled")` if it has none — in both, so the
  tab never reads `Edit ` with nothing after it.
- **Set them in `handle_params/3`**, where the record is loaded, so live
  navigation from one record to the next updates both, and again after a
  save or rename that changes the name. Core's admin `on_mount` clears
  `page_heading` and `page_heading_path` on every `handle_params` after the
  first (a `push_patch` within the LiveView), before the page's own runs, so a
  heading set for one live action never sticks to another; a heading set only
  in `mount/3` lasts until the first patch.
- **The record has a page of its own** (a contact's overview, a post's
  page): set `page_heading_path` to it. The name in the bar then links there —
  the way back that the record crumb used to be. With no such page, leave it
  out and the name is plain text.
- **New-record pages** (`New contact`) and **record pages** (title = the
  record's name) are unchanged: they set no `page_heading`.
- Core's own pages use `PhoenixKitWeb.PageHeading.assign_edit(socket, name,
  path: …)`, which does all of the above. A module may call it once its core
  floor has it; until then it assigns the three keys itself.
- **On an older core** the bar does not know `page_heading` and shows
  `page_title`, so the header reads `Contacts / Edit Jaan Mets` — acceptable,
  and the reason not to feature-detect.

What the bar does with it (`app_layout`'s `page_heading` attr): `nil` or `""`
shows `page_title`, exactly as before. When the heading is shown and differs
from `page_title`, the visible name is `aria-hidden` and `page_title` is read
out in its place (`sr-only`), so a screen reader still hears "Edit". With
`page_heading_path` the name is one link named by `page_title`
(`aria-label`). The tab (`live_title`, a host root layout) always reads
`page_title`, which is also the only assign LiveView live-updates the tab from.

## Settings pages: the ▾ comes by itself

`/admin/settings` is the Settings overview: every settings section the viewer
can open, and a search across what they change. `Settings` as a section links
there, so every settings page already leads back to it.

On a settings page the bar also puts a ▾ on the level right under `Settings`
(the one that names the section) listing the other sections, each a link:

    Admin Panel / Settings / Users ▾
    Admin Panel / Settings / Media ▾ / Buckets / Main

A page does nothing for it. The bar adds it when `page_section_path` is
`/admin/settings` and `current_path` is a section the viewer can open
(`PhoenixKitWeb.Live.Settings.Sections.with_switcher/1`): on the first crumb
when the page has crumbs, on the title otherwise. That is why rule 3 matters
here: a page under a section whose first crumb is not the section gets the ▾
on the wrong word. A switcher the page sets on that level itself is kept.

The sections are the subtabs of the Settings menu entry, so a module's
settings page is in the list, on the overview and in its search as soon as
the module declares the tab; what the overview says about it is the tab's
`metadata` (`PhoenixKit.Dashboard.SettingsCatalog`).

## Where the assigns are set

Set them in `mount/3` or `handle_params/3` and pass them through to
`app_layout` (`page_title={@page_title} page_section={@page_section} …`,
and `page_heading={assigns[:page_heading]}
page_heading_path={assigns[:page_heading_path]}` on an edit page). A plugin
LiveView that renders in the admin shell without its own layout call needs
nothing: `layouts/admin.html.heex` passes all of them on from its assigns. Labels go through the
module's gettext backend like any other string; a record's name is data and
is not translated.

## Checking a module

- `rg -n 'page_title' lib/<module>/web` — every page sets one, none carries
  ` — `, ` - ` or ` / `.
- `rg -n 'page_section' lib/<module>/web` — every non-landing page sets it to
  the module (or `Settings`), with a path.
- Open a record page and its edit page: the edit page's bar shows the record
  page's trail, ending in the record's name; its tab says `Edit <name>`.
- `rg -n 'gettext\("Edit"\)' lib/<module>/web` — an edit page titled just
  `Edit` still has the old shape.
