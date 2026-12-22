# Public CSS split: a lean stylesheet for the host's own pages

**Status:** plan, not built. Reviewed by the panel (see "Panel review" at the end).

## The problem

The installer adds PhoenixKit to the host's one stylesheet, `assets/css/app.css`:

```css
/* PhoenixKit Integration - DO NOT REMOVE */
@source "../../deps/phoenix_kit";
@source "../../../phoenix_kit";
@import "./_phoenix_kit_sources.css";   /* every module's css_sources/0 */
```

and turns daisyUI's `themes: false` into `themes: all` (`PhoenixKit.Install.CssIntegration`, and
`enable_daisyui_themes/2` in `mix phoenix_kit.update`). Tailwind then emits every class the admin, the
user dashboard and every installed module use, plus all 35 daisyUI themes. On a real host that is
**535 KB (76 KB gzipped)**, and the host root layout links it on every page, public ones included.

Liftavo split it by hand: its own public pages link a `site.css` built without the kit's sources and
without the theme pack (**21 KB gzipped**, computed styles identical on 9 pages at 2 widths), and the
kit's pages keep `app.css`.

## Facts the design rests on

- **Kit pages render in the host's root layout.** Every kit browser route pipes through the host's
  `:browser` pipeline (whose `put_root_layout` is the host's `root.html.heex`) plus the kit's
  `:phoenix_kit_auto_setup` pipeline (`PhoenixKitWeb.Integration`). The kit's own
  `PhoenixKitWeb.Layouts.root` is only a fallback. So one `<link>` in one layout serves both kinds of
  page; a split has to choose the stylesheet per request.
- **`:phoenix_kit_auto_setup` runs on every kit page route and on no host route.** It is the natural
  place to mark a request as a kit page (`conn.private[:phoenix_kit_page] = true`). A LiveView's root
  layout is rendered once, on the dead (HTTP) render, where `@conn` is present; live navigation never
  re-renders the root layout and never crosses a `live_session`, and kit and host routes are in
  different live sessions, so the choice made on the dead render holds for the page's life.
- **The kit hardcodes `app.css` in two places:** `layouts/dashboard.html.heex` links
  `/assets/css/app.css`, and the fallback `layouts/root.html.heex` links `~p"/assets/app.css"` (the
  Phoenix 1.7 output path; 1.8 writes `priv/static/assets/css/app.css`; that inconsistency is worth
  fixing on its own).
- **Host pages render kit components too:** a language switcher, the theme toggle, `<.user_avatar>`,
  the consent banner in the host's app layout, `<.pk_link>`. Their classes come from the kit's sources.
  A stylesheet without any kit source loses them; Liftavo's pages did not use any it lacked, which is
  why its computed styles matched.

## Design

**`app.css` stays exactly what it is: the full stylesheet, used by kit pages.** Nothing an existing
host has changes unless it opts in, and the two hardcoded links stay right.

**Opt-in:** `mix phoenix_kit.update --install-css-split` (a patch with a ledger ID, `public_css_split`,
so it follows the rules of the other optional edits: recorded in `.phoenix_kit.exs`, declinable,
never re-added once removed). It does three things, and refuses (printing the manual steps) when it
cannot find the stock shapes it edits:

1. **Writes `assets/css/site.css`**, the public entry point. Its content is the host's own styles,
   shared with `app.css` through an import rather than a copy, so the host keeps one place for them:

   - `assets/css/site.css`: what `app.css` had before PhoenixKit touched it: `@import "tailwindcss"
     source(none)`, the host's `@source` lines, heroicons, daisyUI with the host's own theme setting
     (`themes: false` plus its `daisyui-theme` blocks on a stock `phx.new` app), its own CSS.
   - `assets/css/app.css` becomes `@import "./site.css";` plus the PhoenixKit block plus `themes: all`.

   *Open question for the build:* whether Tailwind 4 accepts a second `@plugin daisyui` with different
   options in the importing file, or whether the daisyUI plugin line must move out of `site.css` into
   a small `_site_theme.css` that only `site.css` imports. Settle it by running the Tailwind CLI on a
   stock `phx.new` app before writing the generator. If the import route does not work cleanly, fall
   back to `site.css` as a one-time copy of the host's part and say so in the notice (two files to keep
   in step is a cost the host should know).

   `site.css` also gets a commented line the host can enable for kit components used on public pages:
   `/* @source "../../deps/phoenix_kit/lib/phoenix_kit_web/components"; */` (components only: the
   admin LiveViews, which are most of the weight, stay out).

2. **Adds a `site` Tailwind profile** next to the host's profile in `config/config.exs`
   (`--input=assets/css/site.css --output=priv/static/assets/css/site.css`), a watcher in
   `config/dev.exs`, and `tailwind site` / `tailwind site --minify` to the `assets.build` and
   `assets.deploy` aliases in `mix.exs`. These are the edits most likely to meet a hand-modified host,
   so each one is checked for the stock shape and skipped with a printed instruction otherwise.

3. **Changes the root layout's stylesheet link** to a kit helper:

   ```heex
   <PhoenixKitWeb.Components.Stylesheet.link conn={assigns[:conn]}
     public={~p"/assets/css/site.css"} kit={~p"/assets/css/app.css"} />
   ```

   which renders `kit` when `conn.private[:phoenix_kit_page]` is set (and when there is no conn), and
   `public` otherwise. The helper is new core code, so the patch needs the core release that ships it;
   the plug change in `:phoenix_kit_auto_setup` is in the same release.

**Doctor:** reports whether the split is installed, and warns when `site.css` is linked but the
`site` profile or the deploy alias is missing (a production build without `site.css` serves an
unstyled public site, which is the failure to guard).

**Verification step in the notice:** after the first build, compare a few public pages before and after
(the kit cannot know which kit components the host's pages render); the commented `@source` line is
the fix when something lost its style.

## Why not the reverse (a separate `admin.css` for kit pages)

Making `app.css` the lean one and adding an `admin.css` would shrink public pages with no edit to the
root layout's public link, but it breaks every host that updates without opting in: the kit's two
hardcoded links and the host root layout would serve the lean file to the admin. It would have to be
switched on in the same step anyway. Keeping `app.css` full makes "did nothing" the safe state.

## Size of the work

New: the plug flag, the `Stylesheet.link` component, the patch (CSS rewrite, three config/alias
edits with stock-shape detection, root layout edit), doctor check, tests for each edit against stock
and modified fixtures, and a guide page in `guides/`. Roughly the size of the public/admin JS split.
Not built in the 2026-12-22 batch because the Tailwind import question has to be answered on a real
`phx.new` app first, and the alias/config edits need fixtures for the shapes hosts actually have.
