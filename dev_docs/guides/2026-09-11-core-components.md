# Core UI Components

Canonical components for PhoenixKit admin UI. Read this before building admin
forms, lists, or media pickers. Related: LiveView form-id rules and the
landmine warnings are kept in the root `AGENTS.md` ("Admin UI Components").

## Core Form Components

`PhoenixKitWeb.Components.Core.{Input, Select, Textarea, Checkbox}` — canonical form primitives. Use over raw `<input>`/`<select>`/`<textarea>` in new code. They handle `phx-feedback-for`, gettext error display, label wiring, daisyUI styling. Reference: `lib/phoenix_kit_web/users/user_form.html.heex`.

- `class` attr → merges onto the **styled element** (input/label/textarea/checkbox). Pass daisyUI modifiers here: `input-sm`, `select-primary`, `checkbox-accent`, etc.
- `<.input>` also has `wrapper_class` → goes to the outer `<div phx-feedback-for>`.
- Prefer FormField binding: `<.input field={@form[:email]} type="email" label="Email" />`. Raw `name=`/`value=` still works for dynamic field names.
- **Free decimals (quantity, price, weight): `<.decimal_input>`, never `<.input type="number">`.** A browser number control follows the page locale (a typed `2.5` or `2,5` can submit `""`), and `step` blocks `phx-submit` on any other precision. `decimal_input` renders `type="text" inputmode="decimal"` (optional `unit="kg"` suffix; `bare` renders the `<input>` alone for a group of the host's own, e.g. a daisyUI `join` — its `label` becomes the control's `aria-label`) and echoes a typed binary back unchanged; parse the submitted text server-side with `PhoenixKit.Utils.Number.parse_decimal/2` (comma or dot, 3-digit grouping, `:min`/`:max`, `{:error, :empty | :invalid | :below_min | :above_max}`).

- **Password fields a person types their own password into: `<.input type="password" password_toggle>`.** Adds an eye button that shows and hides the value, with LiveView JS commands, so it needs no event and survives a patch. The button lies beside the field's markup on purpose: inside the icon variant's `<label>` it would join the input's accessible name. `phoenix_kit.js` presses every pressed button of a form on `submit`, so a revealed password never goes out as a text input; without that file the button still works. Not for API keys and other secrets, which stay out of `type="password"` altogether (see `IntegrationsUI`).
- **Dates: `<.date_input>` (and so `<.input type="date">`), not a raw `<input type="date">`.** The browser draws a native date field in its own locale (`10/16/2026` on a `16.10.2026` site) with its own picker language. `date_input` shows and accepts the date in the site's `date_format` (visible `type="text"`, caller's `id`, no name) and submits the ISO date through a real `<input type="date">` (caller's `name`, id `<id>-value`) that is invisible once the hook runs; the `PkDateInput` hook commits only on blur / Enter / calendar pick / ✕, so `phx-change` hears a whole date or nothing (a half-typed value never reaches the server; invalid text sets `setCustomValidity`). The calendar button opens a Cally popup in the UI language (vendored in core, lazy-loaded on first open; a host that bundles `phoenix_kit.js` into its own `app.js` sets `window.PHOENIX_KIT_LIB_BASE`); phones (`pointer: coarse`) and a failed load use the browser's picker via `showPicker()`. It clears with ✕ (not on `required`/`disabled`/`readonly`). Pass an `id` (derived from `name` otherwise; names that repeat on a page need distinct ids). The value element takes only `form`, `step`, `list`, `phx-change`, `phx-target`, `phx-value-*` and `data-*`; everything else (`tabindex`, `phx-click`, `aria-*`, focus/key bindings, …) goes to the visible input; `phx-debounce` and attributes meaningless for a date (`pattern`, `maxlength`, …) are dropped; `required` sits on the date input until the hook moves it to the visible one; `readonly`/`disabled` go to both. A rejected entry is announced in a `role="status"` hint (`aria-describedby`). `bare` for a table cell or filter chip. `format`/`locale`/`week_start`/`today` default from Settings, the UI language and the site-zone today, so unit tests need no DB. `<.input type="date">` delegates to it; opt out per call with `native` or host-wide with `config :phoenix_kit, native_date_inputs: true`. Progressive enhancement: the server renders a plain native date input and the hook swaps the roles (`data-enhanced`), so a page with no LiveView (a controller template) still submits the date correctly; in a LiveView page the browser's date input shows for the moment before the socket connects. `<.input type="date">` with an `:icon` slot stays native. Rejection blocks only a native submit (not a `phx-click` save or `novalidate`). Known gap: PkDialog's unsaved-input guard does not see edits to this field. Details: the `DateInput` moduledoc.
- **Times: `<.datetime_input>` and `<.time_input>` (`Core.DatetimeInput`), not a raw `datetime-local` / `type="time"`.** They edit a wall clock **in the site time zone** (Settings → `time_zone`, an IANA id or a legacy offset like `"0"`/`"2"`/`"-5"`; `zone=` for another, e.g. `TimeZone.for_viewer/1`) and show it in the site's `date_format` and `time_format` (12/24 h): the date part is a `<.date_input>`, the time a text field (`17:30`, `1730`, `5pm` …) with a clock button opening a list of times (`time_step`, default 30 min). They submit what the native inputs do (`"YYYY-MM-DDTHH:MM"` / `"HH:MM"`, `""` when empty) through a real named native input that is the visible control on a page with no hook (progressive enhancement like `date_input`) and stays in the form, invisible, once the `PkDateTimeInput` hook runs, so `form/3` in LiveViewTest works. Convert to UTC before casting into a `:utc_datetime` field: `PhoenixKit.Utils.Date.parse_datetime_local/1` (site zone; `/2` takes a zone), back with `format_datetime_local/1` (a `%DateTime{}` value is shifted for you). A quiet notice under the field says the time in the browser's zone when its offset differs at the entered instant (DST-aware), e.g. "Site time (Europe/Tallinn). Your time: Sat 12 Dec, 12:00 (America/New York)."; nothing when they agree; `notice={false}` turns it off, `zone_label` puts the zone after the label. Picks commit at once (`phx-change` fires on a day or a time picked), typing on blur/Enter; each picker closes when it has its answer and Escape closes only the picker, not a surrounding modal. `empty_text="Now"` + `live_clock` show the empty state with the current site time ticking; `default_time` (`"HH:MM"` or `"now"`) fills a date picked with no time. Attrs mirror `date_input` (`field`/`name`/`id`/`value`/`label`/`min`/`max`/`size`/`bare`/`errors`/`rest`). **Not auto-imported** by `use PhoenixKitWeb` (Projects has components of the same names): `import PhoenixKitWeb.Components.Core.DatetimeInput, only: [datetime_input: 1, time_input: 1]`; a module on an older core floor feature-detects `Code.ensure_loaded?(PhoenixKitWeb.Components.Core.DatetimeInput)`. `<.input type="datetime-local">` is untouched. Details: the `DatetimeInput` moduledoc.

- **Form layout** — `<.form_section title icon>` is one card per group of fields (`:subtitle` and `:actions` slots); `title` is optional, for a page whose only card needs no heading. Inside one card, sub-groups take `<.section_header icon title>`, not a hand-drawn divider. The footer is `<.form_actions submit_label …>`: Cancel comes from exactly one of the `:cancel` slot, `cancel_click` (+ `cancel_target` inside a LiveComponent) or `cancel_to`, in that precedence; `submitting_label` is the `phx-disable-with` text (default "Saving…"). All three live in `Core.FormSection` / `Core.FormActions`.
- **Page header action** — the layout's `page_action` map (`%{icon:, label:, navigate:}`) is a navigation chip after the breadcrumb title; add `show_label: true` to write the label beside the icon on `sm` and up (the circle stays on phones). Navigation only — anything interactive goes in `page_toolbar`.

## Buttons and confirmations

One convention for every page of the kit and its modules (approved by the
product owner, 2026-12). Core's own pages follow it; a module adopts it as it
touches a page.

**Order and placement**

1. **Dialogs and form footers** are right-aligned: Cancel (`btn-ghost`) on the
   **left**, the primary or confirm button **rightmost**. A destructive confirm
   is `btn-error`, rightmost, and says what it does ("Move to trash", "Delete
   forever"), never "OK". `<.confirm_modal>` and `<.form_actions>` already do
   this.
2. **Delete inside an edit form** sits at the far left of the footer
   (`mr-auto`, an outline error button) or in a Danger zone card, away from
   Save.
3. **Left-aligned action rows** (cards, inline toolbars): primary first,
   destructive last and set apart (`ml-auto` to the far right, an icon, the
   error tint). Page-header actions: the primary one rightmost. **Row ⋮
   menus** (`<.table_row_menu>`): the destructive item last, after a
   `<.table_row_menu_divider />`.
4. **Inline Save/Cancel rows** (a rename field): Cancel, then Save, the same
   pair order as a dialog.

**Asking first**

5. **No browser `confirm()`.** It freezes the page and looks foreign. A plain
   `data-confirm="Delete this?"` already asks in the kit's own dialog (see
   below), so existing call sites need no change; new code says what the
   dialog's button does with `confirm_attrs/2`.
6. **Reversible destructive action in a dense row or card** (Move to trash,
   Remove from list, Detach): the two-step `<.confirm_button>`, no dialog.
   **Irreversible or wide** (Delete forever, Revoke all, Empty trash): a
   dialog, through `confirm_attrs/2` or `<.confirm_modal>`.

**`<.confirm_button>`** (`PhoenixKitWeb.Components.Core.ConfirmButton`,
imported by `use PhoenixKitWeb`): the first click (or Enter/Space) arms it,
it turns red and says `confirm_label` ("Confirm?") for `timeout` ms (3000); a
second click at least 350 ms later fires its `phx-click` with its
`phx-value-*` and `phx-target`. The second click of a double-click, a held
Enter, Escape, focus or a press elsewhere and the timeout never fire it. It
keeps its width (both labels share one grid cell; an icon-only button shows
the confirm label as an overlay), a polite live region announces it, and
the armed state is client-side only (`data-pk-armed`, kept through LiveView
patches by `JS.ignore_attributes/1`).

    <.confirm_button phx-click="trash" phx-value-uuid={f.uuid}
      icon="hero-trash" label={gettext("Move to trash")} />
    <.confirm_button phx-click="detach" phx-value-uuid={p.uuid} phx-target={@myself}
      icon="hero-x-mark" icon_only label={gettext("Remove %{name}", name: n)} size="xs" />

Attributes: `label` (required; the accessible name when `icon_only`),
`icon`, `icon_only`, `confirm_label`, `variant` (as `<.button>`'s, default
`ghost`; armed is always red), `size` (default `sm`), `timeout`, `type`,
`class`, and the rest (`phx-*`, `id`, `disabled`, `form`, `name`, `value`).

**`confirm_attrs(message, opts)`**: the attributes that make any clickable
element ask in the kit's dialog — `data-confirm` plus the dialog's words.
`message` is the question and the dialog's title; `title:` puts a title
above it instead, `label:` names the confirm button (default "Confirm"),
`danger: true` makes it red with a warning icon (a red trigger, `btn-error`
/ `text-error`, is red without it).

    <.button variant="error" phx-click="delete" phx-value-uuid={@post.uuid}
      {confirm_attrs(gettext("Delete this post?"), label: gettext("Delete forever"))}>

**Row menus**: `<.table_row_menu_button confirm={gettext("Delete this user?")}>`
asks in the dialog (its button says the item's `label`, red for
`variant="error"`); `two_step` makes the item itself the two-step button
(`confirm_label` to reword it). `<.table_row_menu_link confirm=…>` and the
`Core.ContextMenu` items take the same.

**How `data-confirm` becomes the kit's dialog**: `phoenix_kit.js` listens for
clicks on `window` in the capture phase, before LiveView (`phx-click` and
links, window bubble listeners), `phoenix_html` (`data-method`, its own
`data-confirm`) and a form's submit. A click on an element with
`data-confirm` or `data-pk-confirm` (or inside one) is stopped and the
dialog is built on the fly (`dialog.modal` with `confirm_modal`'s classes,
`showModal()`, Cancel focused). Cancel, Escape and the backdrop abort and
give focus back to the trigger (to the ⋮ when it sat in a row menu, which
closes on `pk:confirm-open`; to the `<summary>` or nearest visible focusable
ancestor when a patch hid it). Confirm clicks the element that was clicked
again (the closest link, button or `phx-click` inside the `data-confirm`
one, so a wrapper works) and lets that click through, so the action is
exactly the one the element always had; `phoenix_html`'s
`phoenix.link.click` for it is stopped on the document, so the browser is
not asked a second time. A middle or Ctrl/Meta/Shift click on a link asks
too, then opens it in a new tab. Alt+click on a plain link (no `phx-click`
on or around it, not a LiveView link, no `data-method`) is the browser's save
gesture and is left alone; anywhere else it asks. A trigger re-rendered while the dialog was
open is found again by its `id`; if a patch changed what it does (its
`phx-click`, `phx-value-*`, `href`, `data-confirm` …) Confirm runs nothing.
With `<html data-pk-native-confirm>` the bulk-select hook asks through
`confirm()` itself (it prevents the click, so `phoenix_html` would not).
Default button words follow the
page's `lang` (a table kept equal to the `.po` files by
`test/js/confirm.test.cjs`); the trigger's `data-pk-confirm-label` /
`-cancel` / `-title` / `-danger` win. `<html data-pk-native-confirm>` hands
plain `data-confirm` back to the browser for a host that wants it
(`data-pk-confirm` still asks in-app). A page that does not load
`phoenix_kit.js` keeps `phoenix_html`'s browser box — which is why
`data-confirm` is the attribute to write, not `data-pk-confirm`.

## Offline status and the unsent-work guard

Opt-in groundwork, used by no core page yet (guide:
`dev_docs/guides/2026-12-11-offline-foundation.md`). A
`data-pk-connection-watch` element makes `<html>` carry
`data-pk-connection="online|offline|reconnecting"` (style a status badge
with CSS alone; `pk:connection` event for JS). `data-pk-unsent-guard` on a
form's wrapper asks the browser's leave-page question after an edit made
with the connection down, until it has been back `data-pk-unsent-settle-ms`
(3000, or `"manual"` + a `pk:unsent-clear` event). The browser outbox
(`window.PhoenixKitOffline.store(ns)`) needs `config :phoenix_kit, :offline,
enabled: true` and `<OfflineMarker.offline_marker scope={…} />` on the page.

## Core List-UI Components

The canonical toolkit for admin list views — DnD reorder, bulk-select, sort, strategy reorder, load-more pagination. All live in `lib/phoenix_kit_web/components/core/`. Reference call sites: `phoenix_kit_projects`' `projects_live.ex` / `tasks_live.ex` / `templates_live.ex`.

- **Toolbar row** — `<.table_default>` draws one row above the list: `:toolbar_title` (filters, a search) at the start, `:toolbar_actions` before the view toggle, and `:toolbar_primary` — the page's create button — after it, in the far-right corner. The row renders on the plain table too, with no rows, so a filter and its create button never vanish on an empty list. Passing `items=` (or `toggleable`) switches to the card-capable path, whose phone layout is cards; omit `items` for a table that should stay a table. `<.bulk_actions_toolbar>` has a matching `:primary` slot. A module that uses `:toolbar_primary` needs a core floor that carries it — on an older core the button is simply not drawn (only a compile-time warning says why).
- **Fitting columns** — `<.table_default id="…" fit>` drops the least important columns when the table is wider than its wrapper, instead of scrolling sideways or relying on hand-picked `hidden lg:table-cell` breakpoints (the sidebar makes the viewport width a poor guide). Header cells declare it: `lead` on the one column that stays left and takes the slack (the name — put `lead` on its body cell too, so a long name truncates), `priority={n}` on every column that may go (highest number first, `1` last, none = never), and optionally `width="8rem"`. Everything but the lead column is sized to its content and packed against the right edge, so no column floats alone in the middle. The `TableFit` hook measures the real table, hides columns by position through a stylesheet (so stream inserts need nothing), and print shows every column. A user's Columns choice decides which columns exist; `fit` decides which of those there is room for. A module using `fit` needs a core floor that carries it.
- **Sortable** — `<.sortable_tbody enabled={…} event="reorder_x" id="…">` + `<.sortable_row item_id={uuid}>`; `enabled={false}` omits the hook so DnD turns off when sort_by ≠ position. Pair with `<.drag_handle_cell>` / `<.drag_handle_header_cell>` (render the `.pk-drag-handle` the SortableGrid hook reads); outside a table, `<.drag_handle>`. `scope` and `group` (also on `<.draggable_list>`) send values back with the drop and let rows move between bodies. `<.draggable_list>` also takes `input_name` (form mode: a hidden input per item, posted in the order shown, an `input` event per move; an empty list posts one blank value, `[""]`, which is not an id; `on_reorder` becomes optional), `keyboard` (items are Tab stops that move with the arrow keys and Home / End) and `touch_delay` (ms a finger holds an item before it lifts, so a swipe still scrolls).
- **TreeTable** — `<.tree_name_cell depth expandable expanded toggle_event value icon>` is the file-explorer name cell (indent, disclosure chevron, type icon) that composes into `table_default` rows. The consumer owns the walk and the expanded set.
- **BulkSelect** — `<.bulk_select_scope>` wraps the table; selection lives client-side, the hook pushes `%{"uuids" => […]}` on action-click. Children: `<.bulk_select_header_cell>`, `<.bulk_select_cell value={uuid}>`, `<.bulk_actions_toolbar>`. Consumer LVs collapse 0–1 captured uuids to `:all` (a single-row "reorder" is a no-op).
- **ReorderModal** — `<.reorder_modal>` strategy-picker dialog. The consumer LV owns the strategy whitelist (hardcoded string→atom map — never `String.to_existing_atom` on attacker input).
- **Modal `keep_in_dom`** — `<.modal keep_in_dom>` renders the `<dialog>` always; visibility flips via `data-show`. **Pass an explicit `id=`** — the auto-derived id collides when two kept-in-DOM modals share a close-event name.
- **Resizable modal** — `<.resizable_modal id show on_close>` (`PhoenixKitWeb.Components.Core.ResizableModal`) is `<.modal>` with a box the person resizes by its edges and corners (eight grips, the `PkResizable` hook, public like `PkDialog`); it takes the same `on_close`, `close_guard`, `keep_in_dom`, `closeable`, `max_width` (the initial width), the three slots, plus `height` (the initial height, any CSS length; rendered as a custom property that applies from `sm` up, so a phone sheet stays full screen), `min_width`/`min_height` (320/240) and `fullscreen_on_mobile` (default true). The dialog stays centred, so a drag moves both opposite edges. **`id` is required: the size is kept in the browser (`localStorage`, key `pk:resizable:<id>`), shared by every page of the site that renders a dialog with the same `id`** — give two different dialogs two different ids, and one dialog the same id wherever it appears if it should keep one size. A double click on a grip forgets it; the kept size is clamped to the minimum and the viewport before it is written. Below `sm` there is nothing to resize (no grips, no kept size applied). Not keyboard-resizable. The options the hook reads from the **box** are attributes of the component, because rest attributes land on the `<dialog>`: `min_viewport` (where resizing starts, `640` px or a rem length such as `"64rem"`), `grip_breakpoint` (`"sm"` / `"lg"`, to match it), `portrait_top` (in a portrait window the box hangs from its top and keeps a separate size), `important` (for a box whose size classes are `!important`) and `swallow_drag_click`. A box that is not this component (the media viewer's) carries `phx-hook="PkResizable"`, the same `data-*` attributes and `<.resize_grips />` itself.
- **SortSelector** — `<.sort_selector sort_by sort_dir options manual_field>`; select sends only `sort_by`, arrow only `sort_dir` (race-free). `manual_field={:position}` hides the direction toggle. Accepts `id` (default `"pk-sort-selector-#{event}"`). `label` (off by default) shows a visible "Sort by" before the control.
- **TableRowMenu right-click** — flag the row `data-row-menu-context` (`<.table_default_row data-row-menu-context>`, or `card_context_menu` on `<.table_default>` for cards) and a right-click opens the `<.table_row_menu>` rendered inside it at the pointer. A flag, not the menu id; omit it to turn the gesture off. Fields, a text selection and rows with no menu keep the browser's own menu. Use `Core.ContextMenu` only when rows have no `⋮` menu of their own.
- **Changing a row's value from the row (a status)** — the boss's "everything on a row clickable": the value's badge opens a small menu of the choices (`<.table_row_menu id label>` with a `:trigger` slot holding the badge, which replaces the ⋮ inside the same trigger button, so placement and closing are the RowMenu hook's), and the row's ⋮ menu has a side list (`<.table_row_menu_submenu label icon>`: opens on hover; click, Enter or → toggles it and focuses its first item; ← / Esc back to the entry with the list closed (focus alone never opens it); one side list open at a time; opens on the inline end, the other side when there is no room; on a `dir="rtl"` page ← and → swap and it opens on the left; closes with the menu). The items of both are `<.table_row_menu_choice label dot_class selected phx-click phx-value-…>` (`menuitemradio`; the current one ✓, `aria-checked`, `aria-disabled` but still focusable, rendered without its `phx-*` bindings, so a click on it does nothing). The side list's behaviour is a delegated listener next to `RowMenu` in `phoenix_kit_admin.js` (admin, as RowMenu is); the label ("Change status") is the caller's string. A module whose core floor predates them feature-detects `function_exported?(PhoenixKitWeb.Components.Core.TableRowMenu, :table_row_menu_submenu, 1)` after `Code.ensure_loaded?/1` (the three arrived together). Reference: `phoenix_kit_publishing`'s post list.
- **Columns** — `<.column_settings_modal show columns selected>` (or `sections` for several tables in one modal; a column's optional `group` heads the Available list) is the live column picker: no Apply step, every change applies at once. Implement its events with `PhoenixKitWeb.TableColumns.handle_event/5` and read with `load/2` — each user's choice is the `"columns"` field of their `PhoenixKit.Users.ViewPrefs` for the table's key, Reset takes it back out so they follow the default again, and a site-wide setting can be that default (`site_default:`). A column marked `filterable: true` gets a filter toggle, kept per user as `"column_filters"` (`TableColumns`' "Per-column filters"). Always-on columns (Name, Actions) stay out of the spec; the table draws them around the list. Never keep a column choice in a setting or in `custom_fields`.
- **Reorder writes** — `PhoenixKit.Utils.Reorder.reorder(schema, ids, field, opts)` rewrites `field` to each id's 1-based position. `key:` matches on another column than `:uuid` (a code, an integer id); `max_ids:` caps the deduplicated payload (default 500, `{:error, :too_many_uuids}` above it).
- **Pagination** — `<.load_more>` for embeddable / DnD-aware lists (rows append, selection persists; `has_more` in place of `total` when nothing is counted); `<.cursor_pager>` for Previous/Next over a cursor; `<.pagination>` for standalone pages with deep-linkable state. An admin list's footer is `<.pagination_bar>` (count, pages, rows per page with Auto), with `PhoenixKitWeb.PageSize` behind it: append `PageSize.url_params()` to the list's `UrlState` params, call `PageSize.mount/1` in `mount/3` and `PageSize.handle_change/2` for `change_per_page`. The size is one per person, remembered across every list that does this. A view with no URL of its own (a LiveComponent) passes `on_page` and `target` in place of `build_url`: the pages are event buttons and the selector's `change_per_page` goes to `target` too. `ends` keeps the first and the last page one press away (`1 … 6 7 8 … 51`). `fit={:grid}` makes Auto count the tiles of the CSS grid (or the rows of the table body) named by `table_id` instead of snapping to an option, and `fit_key` says when to count again; cells that are not items carry `data-fit-taken`. The media browser's footer is the worked example (`MediaBrowser.fit_key/1`, `next_page_size/2`).

## Pickers, uploads and per-record files

- **Tree picker** — `PhoenixKitWeb.Components.TreePicker` (a LiveComponent) is every choice of a place in a hierarchy: a parent, a move target, a folder. Never an indented flat `<select>`. Build the tree with `PhoenixKit.Utils.Tree` (`from_flat/2`, `root/2`, `prune/2`); query subtrees and ancestors with `PhoenixKit.Utils.TreeQuery`. The picker sends `{TreePicker, id, value}` to the host LiveView and, with `name`, posts through hidden inputs; it only accepts ids its tree offers, but the host re-checks the pick against live data before acting.
- **Uploads** — `PhoenixKitWeb.Attachments` is the upload toolkit for module file forms: `allow/4`, `store/4` (base name only, core's type classifier, filed by the record's folder rules, never raises) and the shared messages. A module's own form keeps its state; this is the part every form repeated.
- **Audio recorder** — `<.audio_recorder>` (`PhoenixKitWeb.Components.Core.AudioRecorder`, a LiveComponent behind a function component) records from the microphone and owns its upload, so a page has no hook, no hidden form and no `allow_upload`. The page gets `{:audio_recorded, id, %{data:, format:, content_type:, duration:}}`; inside a LiveComponent pass `target={@myself}` and take it in `update/2`. `format={:wav_16k}` is for speech-to-text, `format={:native}` for storing and playing back. It may sit inside a page's `<form>`: its own upload form goes through a `<.portal>`, because a browser drops a nested form. A problem shows under the button unless `errors={:notify}`, which sends `{:audio_recorder_error, id, reason}`. `start_button={false}` hides its own button until it records, and `AudioRecorder.start/2` (a chainable `JS.dispatch`) starts it from a button of the page's — an attach menu's "Record". `upload={@uploads.name}` puts the clip into a page's own upload instead of sending it, so a recording joins the other files with their limits, progress, cancel and consume path (the comments module's voice notes work this way). Recording only: no storage, no text area, no AI.
- **Per-record folders** — `PhoenixKit.Modules.Storage.ResourceFolders` resolves a record's media folder through the host's `:attachments_parent_folder` / `:attachments_folder_name` hooks, attaches and detaches files (from the row read under a lock), and writes pointers such as an avatar with `point_at/6`. A pointer is one key written by these functions — never set it by replacing a record's whole map from a form.
- **Per-user view preferences** — `PhoenixKit.Users.ViewPrefs` (`get/2`, `put/3`, `delete_fields/3`) holds a user's choices for a view under a key, one row per user and view; a write patches fields, so two tabs changing different fields both keep theirs. Nothing there raises.

## People: chips, the card and the drawer

- **`<.person_chip>`** (`PhoenixKitWeb.Components.Core.UserInfo`, imported everywhere): THE look for a person in running text and in lists — a mention (`<.mention_text>` renders it), a task's assignees, a reviewer. Attrs: `person` (a user or a map of its fields), `name` (wins over the person's display name), `uuid` (the click opens their card), `href` (followed on a modifier click), `class`. Spans only (fits in a `<p>`), sized in `em` so the name sits on the line's baseline and the line never grows, neutral and never underlined even inside markup that styles every `<a>` as a link, face from the cropped upload, OAuth picture, or initials. Pass the viewer’s `scope` to enable Gravatar for viewers with the `users` permission. Never hand-roll a person pill: use this, so a tag and an assignee look the same.
- **`<.user_avatar_group>`** (same module): several people as a small overlapping stack of faces with "+N" for the rest — who is assigned, who is editing a language. Never hand-roll an avatar stack. Attrs: `people` (required; `%User{}`s and/or `%{user: %User{} | nil, name:, uuid:}` maps, mixed; an entry's `name` wins over the display name, a `nil` user shows the initials of `name` on a neutral circle; people with the same `uuid` count once, the first entry wins, entries without a uuid stay as given), `max` (faces shown, default 4), `extra` (nil, the default, counts "+N" as `length(people) - max`; given, it *replaces* that count and is the whole "+N", the number of people not drawn as a face. Use it when you already trimmed the list, and pass at most `max` people then: people past `max` in the list are neither drawn nor counted; `0` never shows "+N"), `size` (`xs` default, `sm`, `md`), `scope` (Gravatar only for viewers with `users`, as `person_chip`; `gravatar` true/false overrides), `tooltip` (default true: native `title` "Anna, Ben and 2 others", plural-aware; the same text is the accessible name either way, never empty: faces without a name count among the others, and with no name at all it reads "3 people"), `drawer` (default false: adds `data-people` with every uuid given, so a click, Enter or Space opens the people drawer), `class`, global attrs. Spans only, no JS of its own. A module that must still run on an older core feature-detects it: `Code.ensure_loaded?(PhoenixKitWeb.Components.Core.UserInfo) and function_exported?(PhoenixKitWeb.Components.Core.UserInfo, :user_avatar_group, 1)`, with its own stack as the fallback.

  ```heex
  <.user_avatar_group people={@editors} scope={@phoenix_kit_current_scope} />
  <.user_avatar_group people={@assignees} max={3} size="sm" drawer />
  <%!-- the list is trimmed to max (4): 4 faces and "+N" for everyone else --%>
  <.user_avatar_group people={Enum.take(@editors, 4)} extra={@editor_count - 4} />
  <%!-- or show five: raise max with the trim --%>
  <.user_avatar_group people={@first_five} max={5} extra={@total - 5} />
  ```
- **The card**: any element with `data-mention-user="<uuid>"` opens that person's card in a small box beside it (a bottom sheet under 640 px), from `GET <prefix>/people/:uuid/card` (`PersonCardController`: admin-area viewers only; email and Open profile only with `users`; modules add buttons with `person_actions/2`). A card that cannot be loaded says so; the page never navigates. Ctrl/⌘/Shift/middle clicks follow the element's `href`; a chip inside an editor is the editor's.
- **Several people**: an element with `data-people="uuid,uuid,…"` (a task's assignee group) opens the side drawer with every person's card (at most 20). A chip inside it still opens its own card.
- From JS: `window.PhoenixKitInternals.openPersonCard(uuid, anchorEl)` and `openPeopleDrawer([uuid, …])`.
- The `@` suggestion list's people carry `avatar: %{url, style, initials, gradient}` (`UserInfo.avatar_brief/3`) and `subtitle` "@username" (plus the email only for a searcher holding `users`); a Leaf host maps `subtitle` to Leaf's `sublabel`.

## Multilang Form Components

`PhoenixKitWeb.Components.MultilangForm` — `<.multilang_tabs>`, `<.multilang_fields_wrapper>`, `<.translatable_field>`, plus helpers `mount_multilang/2`, `handle_switch_language/2`, `merge_translatable_params/4`. Forms `import` it and call `mount_multilang(socket)` in `mount/3`; an EDIT form passes `open_on: :viewing_language` so it opens on the tab of the language the admin is viewing the page in (a new record keeps the default, the main language, which holds its required fields).

**Wrapper scope rule** (load-bearing): `<.multilang_fields_wrapper>` wraps translatable fields **only**. The wrapper's id includes `@current_lang`, so a switch causes morphdom to re-mount everything inside. Non-translatable fields (pricing, status, actions) render as siblings outside the wrapper or they lose state on every switch.

**Language switching:** client-side skeleton toggle + 150ms trailing debounce on the server. `mount_multilang/1` attaches a `:handle_info` hook via `Phoenix.LiveView.attach_hook/4` that intercepts the timer message — consumers don't need a `handle_info` clause. LiveComponent fallback: rescue `ArgumentError` from `attach_hook` and add the clause manually. The `switching_lang` attr is a backwards-compat no-op.

**Something beside each language — `:item_extra`:** `<.language_switcher>` (`PhoenixKitWeb.Components.LanguageSwitcher`, every variant) takes an optional `<:item_extra :let={lang}>` slot, rendered right after each language's item — outside its button or link, so it may hold its own controls — with the language map (`:code` always set). Use it for per-language decoration such as `<.user_avatar_group>` of who is editing that language; return nothing for a language that has none. Without the slot the markup is byte-for-byte what it was. A module that must still compile and run on an older core detects it with `function_exported?(LanguageSwitcher, :language_switcher_slots, 0) and :item_extra in LanguageSwitcher.language_switcher_slots()` (after `Code.ensure_loaded?`), and passes the slot entries in a dynamic attribute map rather than a `<:item_extra>` tag, so an older core never sees an undeclared slot: wrap the content in a slot of your own component and hand it on with `<.language_switcher languages={@langs} {%{item_extra: @item_extra}} />`.

**Translatable fields:** `<.translatable_field>` takes `changeset={@changeset}` (not FormField) — its behavior changes with the active tab (primary-language vs JSONB-backed secondary). When mixed with `<.input>`/`<.select>`, the LV keeps both `:changeset` and `:form = to_form(changeset)` in sync via a private helper from mount/validate/save-error paths.

## Layout Wrapper

PhoenixKit LiveView templates use `<PhoenixKitWeb.Components.LayoutWrapper.app_layout>` (NOT `Layouts.app`):

```heex
<PhoenixKitWeb.Components.LayoutWrapper.app_layout
  flash={@flash} page_title={@page_title} current_path={@url_path}
  project_title={@project_title} phoenix_kit_current_scope={@phoenix_kit_current_scope}
  current_locale={assigns[:current_locale]}>
  <!-- content -->
</PhoenixKitWeb.Components.LayoutWrapper.app_layout>
```

Only `flash` is required. Note: the assign is `@url_path`, the attr is `current_path`. Full attr list: `lib/phoenix_kit_web/components/layout_wrapper.ex`.

## MediaBrowser Component

Embeddable media UI (folder tree, grid/list, upload, search, selection, trash): `lib/phoenix_kit_web/components/media_browser.ex`. Full attrs/behavior: `dev_docs/guides/2026-07-27-media-browser.md`.

**One-line embed** — the macro injects upload setup, the `"validate"` stub, and the `handle_info` delegator:

```elixir
use PhoenixKitWeb.Components.MediaBrowser.Embed
```

```heex
<.live_component module={PhoenixKitWeb.Components.MediaBrowser}
  id="media-browser" parent_uploads={@uploads} />
```

`parent_uploads={@uploads}` is required (LiveView `allow_upload` constraint). Key attrs: `scope_folder_id`, `on_navigate={:navigate}` (controlled mode), `initial_params`, `admin`, `select_mode`.

**Duplicate:** `allow_link` (default off, never in a picker) adds "Duplicate" to a file's menu and to the selection bar: the move dialog's folder tree opens, and the folder picked gets a link to the same file (a `FolderLink`) — nothing is copied, and removing the file from that folder later removes only the link. Files only, inside the scope; a file with no home folder is not offered it (the folder would become its home). The Media page passes it only with `config :phoenix_kit, media_allow_link: true` (read at runtime), and never to a restricted viewer of a site library.

**Picker:** `picker` makes it a window for choosing files for a slot (`pick_mode`, `max_select`, `selected`, `notify`, `folder_labels`, `folder_actions={false}`, `allow_move` (drag the pick to a folder), `subtree_toggle` (an "Include subfolders" switch), `per_page`) — the moduledoc's "Picker" has the attrs and the three messages the host must handle; a host that stops rendering a browser calls `MediaBrowser.unregister_browser/1`.

**Removal guard:** `config :phoenix_kit, :file_removal_guard, Mod` (`PhoenixKit.Modules.Storage.RemovalGuard`) makes every MediaBrowser — the Media page included — ask the module where a file is in use before it is trashed or deleted, on a server dialog (a browser's `removal_guard` overrides it, `false` goes without; a host passes the acting person's role-narrowed scope as `phoenix_kit_current_scope`). Only a file that really disappears is asked about (`Storage.removal_plan/2`); the module fails closed. Not covered: `prune_trash`, host jobs, the API, "Delete all orphaned". The moduledoc's "Removal guard" has the flow.

**Page size:** outside a picker the page size is the viewer's own (25, 50, 100 or Auto, the default), kept in their view preferences under `"media"`; a host's `per_page` is a picker's only. Auto is as many full rows as the browser's scroll column shows, measured in the browser (`PageSizeAutoFit`), so the first listing of a visit is at 50 and the measured one follows. Under Auto a navigation past page 1 carries `per_page` beside `page`, because the page number means nothing without it, and a re-measure asks the host to replace the history entry (`replace: true` in the navigation). `Embed` does both; a host that wires controlled mode by hand keeps `per_page` in its URL and hands it back.

**URL sync (shareable folder deep links):** `use …Embed, url_sync: true` puts folder/search/page/per_page/view/file in the URL via lifecycle hooks (`attach_hook`, **not** injected clauses) — composes with a host LV that has its own `handle_params`/`handle_info`. Reference: `lib/phoenix_kit_web/live/users/media.ex`.

## MediaSelectorModal Component

The pop-up file picker (grid, search, type filter, upload) a form opens for one slot or a gallery: `lib/phoenix_kit_web/live/components/media_selector_modal.ex`. Its moduledoc is the reference: every attr and the required host wiring (`handle_info({:media_selected, uuids}, …)`, or `notify:` for a LiveComponent consumer).

**Pick by ID:** the header's ⋮ → "Enter a media ID…" opens a small form that takes a file's uuid and picks it as a click on its tile would (`:single` confirms at once, `:multiple` adds to the selection). Only a file the grid could list is taken (scope, owner, live, and the type when `lock_file_type`); an unknown or out-of-reach uuid answers "No file with that ID". So a form needs no raw "media ID" text field of its own. `allow_id_entry={false}` removes the option.

## FeaturedImage Component

One entity's "main image" (order/product image, logo, avatar): a thumbnail, an always-visible Change/Remove menu and the whole media-picker protocol — `lib/phoenix_kit_web/components/featured_image.ex`. Reach for it instead of hand-writing the pencil/×/picker trio; the moduledoc has every attr and the host wiring.

```heex
<.live_component module={PhoenixKitWeb.Components.FeaturedImage}
  id="order-featured" uuid={@order.featured_image_uuid}
  picker_scope={@order.storage_folder_uuid && {:folder, @order.storage_folder_uuid}}
  phoenix_kit_current_user={@current_user} readonly={@order.deleted?} />
```

```elixir
def handle_info({PhoenixKitWeb.Components.FeaturedImage, "order-featured", {:set_featured, uuid}}, socket)
```

- **The `:set_featured` handler is required** (`uuid` is a file uuid, or `nil` on Remove) — without it the choice is silently dropped. Same payload shape as `MediaBrowser`'s `:featured`.
- **Controlled and write-free:** it draws only the `uuid` you pass and writes nothing; you authorize, persist and assign the new value back. It checks that a chosen file exists, is an image and is not trashed — never that the user may change this entity.
- **`picker_scope`** is `{:folder, uuid}`, `:lazy` (folder created on the first click: answer `:scope_requested` with `send_update(FeaturedImage, id: id, open_picker: true | false)` or `error: msg`) or `nil` (choosing unavailable; the modal is never mounted).
- The picker renders through `<.portal>` so it can sit inside a host `<.form>`; `has_element?/2` cannot see into it in tests — assert on `#<id>-portal`. Recommended Phoenix LiveView ≥ 1.2.12.
- One `Storage` query per instance: not for lists — draw list thumbnails from data you already have.

## AvatarEditor Component

A person's avatar with its controls: "Browse Media", the crop editor that opens on a pick, "Adjust Crop" and "Reset" — `lib/phoenix_kit_web/live/components/avatar_editor.ex`. The profile settings and the admin's user form both render it; a page that edits an avatar uses it too, so the controls stay the same everywhere.

```heex
<.live_component module={PhoenixKitWeb.Live.Components.AvatarEditor}
  id="user-form-avatar" user={@user} actor={@phoenix_kit_current_user} picker={:media} />
```

- **It writes, at once:** every save goes through `Auth.update_user_fields/2`, and the host hears `{AvatarEditor, id, {:saved, user, message} | {:failed, message}}` (or `send_update(module, id: id, avatar_editor: result)` with `notify: {module, id}`). Assign the saved user back: it draws the `user` it is handed.
- **`actor`** other than `user` names them in the activity entry and notifies the person. **`picker`** is `:own` (the actor's uploads) or `:media` (the site library, under the `:avatar` `UploadsParentFolder` hook).
- Staff acting for a company are refused on every event (`ActingLink.staff?/1`). It may sit in a host `<form>`: the picker goes through `<.portal>`, and the crop slider is detached from the form.
- **Shape:** avatars are drawn in the site's shape (`PhoenixKit.Users.AvatarShape`, Settings → Users → Avatars): draw a person's picture with `<.user_avatar>`, never a hand-made `rounded-full` image, or it ignores the choice. `shape=` overrides it for one avatar; a border or ring on a masked shape is masked away (`AvatarShape.masked?/1`).

## Charts and lanes

`PhoenixKitWeb.Components.Core.Chart` draws zero-JS SVG charts (`<.line_chart>` and friends; imported everywhere through `use PhoenixKitWeb`). `<.chart_lanes>` (`Core.ChartLanes`, imported with `only: [chart_lanes: 1]`) draws rows of horizontal bands on the same x axis: what was scheduled, on or booked over the stretch the chart shows. It knows nothing about the domain; each band says only how it is drawn and in what colour.

```heex
<div class="w-full">
  <div class="h-48"><.line_chart id="price" data={@prices} x_domain={{0, 1440}} step /></div>
  <.chart_lanes
    id="devices"
    x_domain={{0, 1440}}
    marker_x={@now_minute}
    x_format={&clock_label/1}
    rows={[
      %{id: "boiler", label: "Office boiler", note: "22 °C",
        bands: [
          %{from: 360, to: 540, variant: :dashed, class: "text-info", title: "Scheduled"},
          %{from: 380, to: 470, variant: :fill, class: "text-success", title: "Heating"}
        ]}
    ]}
  />
</div>
```

- **Line the lanes up with a chart by giving both the same `x_domain` and the same width** (one wrapper, no padding between). Both place x through `PhoenixKitWeb.Components.Core.ChartScale` (`domain/2`, `fraction/2`, `percent/2`, `span/3`), which is public so a custom overlay can use the same scale.
- **Bands:** `from`/`to` of `nil` run to that edge; `from == to` is a point. `variant` is `:fill`, `:soft`, `:outline` or `:dashed`; the colour is a `text-*` class. `title` (tooltip and screen-reader text) defaults to the label, then to the range through `x_format`. Later bands sit on top.
- **Slots:** `:row_label` (a custom label, e.g. a link), `:band` (content inside each band — a button that opens a booking), `:empty`.
- **Rows:** `row_height` (default `2rem`); with more rows than `scroll_after` (default 12) the list scrolls under a chart that stays put. A row's DOM id follows its `:id`.

Reference: the lanes demos in `phoenix_kit_parent`'s core components showcase.

### Save button with a state

`<.save_button dirty={…} saved={…} />` (`Core.SaveButton`, opt-in import) is a form's Save button that says where the form stands: disabled until something changed, then "Unsaved changes", then "Saved". It only draws — send a `phx-change` from the form with a `key` per form, keep `dirty` / `saved` sets, move the key between them on change and on save (the moduledoc has the six lines). Use it where a change does real work (a different storage profile moves files) and wherever a control that saved on change gave no sign it had.

### Crosshair readout

`<.line_chart hover={:crosshair}>` adds a snapping crosshair with a readout on top of the per-point hover bands (`hover={true}` keeps the native tooltip only; every band carries `data-x` / `data-y` for a host's own hook). `point_note` is a 1-arity function given `%{x, y, index, rank, count}` that returns one more readout line or `nil` — `rank` is the point's place with the series sorted ascending by y, ties sharing a place. `rows` (`%{label:, color:, bands: [{from, to}]}`, bands right-open in x units) lists what runs over the hovered x, in the order given.

### Bar chart readout and axes

`<.bar_chart>` turns into a trend chart with four options, each off by default: `hover={:overlay}` (an instant HTML readout over each bar's whole column, empty bars included, in place of the delayed native `<title>`), `focusable` (a Tab stop per non-empty bar), `x_labels={:auto}` or a list (labels under the bars, each under its own bar; `x_format` for the axis text) and `y_axis` (round steps with figures and gridlines; `y_format`). All of it is HTML beside or over the SVG, no JavaScript. Without them the markup is what it always was.

## Sorting a list by its headers

`PhoenixKitWeb.SortParams` is the server side of `<.sort_header_cell>`: `parse/3` reads `%{by:, dir:}` from the URL against the columns that sort (atoms are matched by name, never made from a param), `toggle/4` answers the header's `toggle_sort` click (flip the active column, start another in its `initial_dir`), and `to_params/2` writes the sort back for a `push_patch`. Merge `to_params/2` into the current query rather than replacing it, so a search or a page in the URL survives the click (the moduledoc example shows how).

One list sorts differently on purpose: `Live.Users.LiveSessions` keeps its sort in `PhoenixKitWeb.Live.UrlState` (URL keys `sort` / `dir`, an unknown column resetting to the default), because UrlState owns that page's whole query string — search, filter, page and sort together. SortParams is for a list that sorts only; migrating live_sessions onto it would change its published URL shape and click behavior, so the two coexist until a deliberate migration.

## Date navigation

`<.date_nav date path today min max>` (`Core.DateNav`) is the previous / today / next header of a page that shows one day at a time. It is stateless: the date lives in the URL, the buttons are `<.link patch>`es built by your 1-arity `path` function, and `handle_params/3` reads it back with `DateNav.parse_param/2` (clamped to `min`/`max`). The optional date picker sits in a form and sends `pick_event` (default `"date_nav_pick"`, `%{"date" => "YYYY-MM-DD"}`) — answer it with a `push_patch`. Short dates in the viewer's language: `PhoenixKit.Utils.Date.short/1` ("3 Oct", "3. okt") and `short_with_year/1`; the order comes from the translation of `"%{day} %{month}"`, never hand-concatenate. `Utils.Date.strftime/3` writes a `%B` that follows the day in the in-date form (`month_name(m, :in_date)`: ru "15 января", et "15. jaanuar"; a heading's `"%B %Y"` keeps "Январь 2024"), and `%p` through `am_pm/1`.

## Image editor

`PhoenixKitWeb.Components.ImageEditor` (LiveComponent) edits a stored image after upload through `PhoenixKit.Modules.Storage.ImageEditing`: crop (with aspect presets), quarter turns, mirroring, straightening, redaction (blur, pixelate, black box), brightness and contrast. It is a plain server-rendered form; the `ImageEditor` hook adds drawing the crop and the areas on the preview.

```heex
<.live_component
  module={PhoenixKitWeb.Components.ImageEditor}
  id={"image-editor-" <> @file.uuid}
  file={@file}
  scope={@phoenix_kit_current_scope}
  on_close={JS.push("close_image_editor")}
/>
```

- **Who may edit:** `ImageEditing` decides from `scope` (owner, Owner/Admin, `"media"` permission). A host that has already authorized the user for the file (MediaBrowser, by folder scope) passes `authorized={true}`.
- **Keep it current:** forward `{:phoenix_kit_file_processed, uuid}` (`Storage.subscribe_to_file_events/0`) as `send_update(ImageEditor, id: id, file_processed: uuid)`. MediaBrowser already does.
- MediaBrowser opens it from a file's menu ("Edit image"); the viewer sidebar has the "Edit image" button (it asks MediaBrowser to open it).

How editing works underneath (the hidden unedited original, versioned URLs, the placeholder while rendering): `lib/modules/storage/README.md` → "Editing images".

## Built-in Dashboard

Tabs, subtabs, badges, context selectors: see `lib/phoenix_kit/dashboard/README.md`.
