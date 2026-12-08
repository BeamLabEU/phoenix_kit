# PDF.js 6.5.438 (vendored)

Served from the host's own origin by PhoenixKit's `:phoenix_kit_js_sources`
compiler (copied to `priv/static/assets/vendor/lib/pdfjs-6.5.438-<hash>.js` and
`pdfjs_worker-6.5.438-<hash>.js`). The media viewer's `PdfPages` hook loads the
library with a dynamic `import()` and hands it the worker's URL, so drawing a
PDF needs no third-party request.

It is only fetched where the browser's own viewer cannot show a framed PDF:
WebKit on iOS and iPadOS draws the first page of one as a picture. Every other
browser keeps the `<iframe>` and never downloads these files.

- Upstream: https://github.com/mozilla/pdf.js — licence Apache-2.0 (`LICENSE`, unchanged)
- Source: npm `pdfjs-dist@6.5.438`, `https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-6.5.438.tgz`
- Tarball integrity (matches the registry record):
  `sha512-vg8Pw1x+AFKy4AMDvhuWl5cOYV8d698UoEANoFFhc79hqXDnZQqnOXoxw3HG907WHOg1JYOvLhP756boddFxpA==`
- Files, both unmodified, from the package's `legacy/build/` (the builds for
  browsers without the newest JavaScript, which is what older iPads run):
  - `pdf.min.mjs`, sha256 `522ad2c83bc8a0010e7f0cc60d0892b77c8d2bf2c9702dc12288311d94270f42`
  - `pdf.worker.min.mjs`, sha256 `b4c8353ded0d88d2e2009574a29eb4e0c3ff7e942ecdf51ef5f71566a9667f31`
- Checked: neither file has a static or relative import. The library starts
  the worker with `new Worker(GlobalWorkerOptions.workerSrc, {type: "module"})`,
  which the hook sets to the vendored worker's URL.

Not vendored: the package's `cmaps/`, `standard_fonts/`, `wasm/` and `iccs/`
directories, and the optional renderer worker (`pdf.renderer.min.mjs`). A PDF
that embeds its fonts and uses ordinary images — what typesetting and office
software writes — needs none of them. One that relies on the 14 standard fonts
without embedding them is drawn in a substitute font, and images in a format
PDF.js decodes with its WebAssembly files (JPEG 2000) may be missing. Adding them means vendoring those directories too and
passing `standardFontDataUrl` / `cMapUrl` / `wasmUrl` to `getDocument`.

Updating it is a deliberate core change: replace both files, update the version,
checksums and paths in `PhoenixKit.Install.ViewerLibraries`, and this README.
The checksums are enforced by a test.
