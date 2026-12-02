# PR #1082 — Fix hover styles on an iPad with a trackpad or a mouse

**Author:** timujinne · **State:** merged at `cb7a7b9cb` · **Reviewed:** 2026-12-02 by Mistral Vibe

**Verdict:** the generated `@custom-variant hover` block is the right mechanism and
the switch is read where it can be (the compiler runs after Mix has loaded
`config.exs`, and the file is rewritten whenever the content differs, so flipping
`css_hover_variant` takes effect on the next compile). Two wording fixes and one
test pin applied here (findings 1 and 2). Verified: `mix test
test/mix/tasks/compile_phoenix_kit_css_sources_test.exs` — 6 tests, 0 failures.

## Checked, fine

- **Content generation is pure and ordered.** `build_content/2` emits the header,
  the sorted `@source` lines, then the variant; with `hover_variant: false` the
  variant is omitted and the sources stay. The installer's and updater's initial
  `_phoenix_kit_sources.css` (header only) is transient by design — the first
  compile rewrites it — and nothing else in `lib/` writes the file, so there is
  exactly one writer of the variant text.
- **The switch semantics** are `!= false`: unset, `nil` or any other value keeps
  the variant on; only `false` turns it off — as the moduledoc says.
- **Docs name the right config file** (`config.exs`, compile-time) in the
  moduledoc, `guides/integration.md` and the external-module guide.
- **No registry drift:** `css_hover_variant` is read only by the compiler; there
  is no central config-key registry that also needed the key.

## Findings

### 1. NITPICK (fixed) — "a phone still gets no hover styles" overstates it

Some Android phones report `(any-hover: hover)` with no mouse attached
(stylus-hover models), and any phone with a Bluetooth mouse does. Those get
hover styles and the stuck-after-tap effect. Wording changed to "a phone with no
hovering pointer" in the three places that said it: the compiler moduledoc, the
`@hover_variant` CSS comment, and `guides/integration.md`.

### 2. NITPICK (fixed) — the `!= false` semantics had no test for a non-`false` value

The `hover_variant?/0` test covered unset and `false` only; added an assert that
`nil` (any value but `false`) keeps the variant on, pinning the documented
"anything else leaves it on".

### 3. IMPROVEMENT - MEDIUM (recorded, not changed) — on by default for the host's own markup

After `mix deps.update phoenix_kit` and one compile, every `hover:` rule of the
host's own stylesheet moves from `(hover: hover)` to `(any-hover: hover)`. That is
the point of the PR and the opt-out is documented in all three docs; the CHANGELOG
entry at release belongs under **Changed** with the opt-out named. A host that
commits the generated file will see a diff in it.
