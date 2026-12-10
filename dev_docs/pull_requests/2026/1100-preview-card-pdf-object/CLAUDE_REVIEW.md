# PR #1100 — Preview card: show a PDF in an `<object>`, as the media viewer does

**Author:** timujinne · **State:** open, merged locally as `6e5f5899d` (PR head `62bf7c8af`, two commits) · **Reviewed:** 2026-12-10 onto `main` (`4fdff8580`)

**Verdict:** correct, and it brings the card in line with the media viewer (cebe9dd41). One
documentation gap, older than this PR, is fixed on top.

## What was checked and holds

- **Same element as the viewer.** `media_canvas_viewer.html.heex` shows a PDF in
  `<object data=… type="application/pdf">` with a fallback inside. The card does the same with
  the same signed `original` URL it used for the `<iframe>`, so the file route, its stored type
  and `nosniff` serve both.
- **The fallback.** The tile inside the object (name, size, Open) is what a browser with no PDF
  viewer shows. The separate `sm:hidden` tile is still needed: below `sm` the object is
  `display: none`, which hides its content too. The comment says so, and the test checks both
  tiles.
- **No duplicate ids.** `file_slide_tile/1` renders no `id`, so a PDF carrying the tile twice is
  harmless.
- **Re-renders.** The `data` URL is the permanent signed URL, the same on every render, so
  morphdom keeps the element and the PDF does not reload on a patch (as with the `<iframe>`).
- **Test.** `preview_card_test.exs` checks for `<object type="application/pdf">`, `data` and no
  `src`, the tile inside, the small-screen tile, and no `<iframe>`.

## Findings

### IMPROVEMENT - MEDIUM — The CSP guide does not say a PDF needs `object-src` (fixed)

Since cebe9dd41 the viewer, and with this PR the card, load PDFs through `<object>`, which
`object-src` governs. `default-src 'self'` covers it, but a host that follows the common advice
`object-src 'none'` gets only the "Open" link, with nothing in the guide to explain it. A file
served from a bucket or CDN needs that origin in `object-src` as well. The PR description
mentions this, but `guides/content-security-policy.md` (the host's reference, shipped in the
package) did not.

**Fix:** a row in "Other directives the kit's features need" for PDFs in the viewer and the card,
and `object-src` added to the bucket/CDN row.

### NITPICK — Not checked on a real iPhone or iPad

The author had no device, and neither did this review. The reasoning is the one cebe9dd41
checked on an iPad. The element and its attributes are the same as the viewer's.
