# PR #1082 — Fix hover styles on an iPad with a trackpad or a mouse

**Author:** timujinne · **State:** open · **Reviewed:** 2026-12-02 at `d1ee3d911` (base `01df96dcd`)

**Verdict:** the code is correct and does what it says. It changes every host's own stylesheet
by default on the next compile, which is the maintainer's call: finding 1.

Run in a scratch worktree with #1081, #1082 and #1083 merged onto main `8ab6d745c`:
`mix compile --warnings-as-errors` (test env), `mix format --check-formatted`, and
`mix test test/mix/tasks/compile_phoenix_kit_css_sources_test.exs test/phoenix_kit/install test/phoenix_kit_web/components/media_canvas_viewer_csp_test.exs`,
675 tests, 0 failures. `mix precommit` and the full suite were not run here.

## Checked, fine

- **The variant compiles as claimed**, on the standalone Tailwind 4.3.3 and 4.1.7 binaries: with
  the block present, `hover:`, `group-hover:`, `peer-hover:`, `has-hover:`, `in-hover:`,
  `not-hover:` and `md:hover:` all come out under `(any-hover: hover)` and no rule is left under
  `(hover: hover)`.
- **The import order does not matter.** The block before or after `@import "tailwindcss"` gives
  the same output on both versions, so a host whose `app.css` imports the generated file first
  is covered.
- **A host's own `hover` variant placed later wins** (`@custom-variant hover (&:hover);` after
  the block: no `any-hover` in the output), as the guide says.
- **The switch is read where it can be.** The compiler runs after Mix has loaded `config.exs`,
  so `Application.get_env/3` sees it; the file is rewritten whenever its content differs, so
  flipping the switch takes effect on the next compile with no source change. A value in
  `runtime.exs` is not seen, and the docs say `config.exs`.
- **The installer's first copy of the file** (`CssIntegration.ensure_css_sources_file/2`) has no
  variant; the first compile rewrites it. Nothing else in `lib/` writes the file.

## Findings

### 1. IMPROVEMENT - MEDIUM — on by default for the host's own markup

After `mix deps.update phoenix_kit` and one compile, every `hover:` rule of the host's
stylesheet, its own pages included, moves from `(hover: hover)` to `(any-hover: hover)`. That is
the point of the change, and the opt-out exists and is documented in both guides and the
moduledoc. Two consequences to accept knowingly:

- A touch-screen laptop (primary pointer a mouse, so nothing changes there) is unaffected, but a
  device whose primary pointer is a finger and that also reports a hovering pointer now gets
  hover styles, and a tap can leave one stuck until the next tap. The guide says so.
- A host that commits `assets/css/_phoenix_kit_sources.css` sees a diff in it.

Not changed here. At release the CHANGELOG entry belongs under **Changed**, with the opt-out
named, not under Fixed.

### 2. NITPICK — "a phone still gets no hover styles" is not true of every phone

The guide, the moduledoc and the CSS comment state it flatly. Some Android phones report
`(any-hover: hover)` with no mouse attached (stylus-hover models are the known case), and any
phone with a Bluetooth mouse does, correctly. Those get hover styles and the stuck-after-tap
effect of finding 1. Suggested wording: "a phone with no hovering pointer". No code change.

### 3. NITPICK — the test of `hover_variant?/0` covers `false` and unset only

`!= false` also keeps the variant for `nil` or any other value, which is the documented meaning
("anything else leaves it on"). Fine as written; one more assert would pin it.
