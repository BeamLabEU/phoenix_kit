# PR #1129: lock to leaf 0.17.2, fresco 0.17.2, etcher 0.33.1, tessera 0.3.14

- **Author:** Sasha Don (@alexdont)
- **Reviewer:** Claude, 2026-12-27, before merge

Verdict: good to merge, no findings.

- Only `mix.lock` changes, four entries. Their outer checksums match the tarballs on Hex.
- The code of all four releases was compared with the version before. The change is
  `Jason` to the built-in `JSON`, and `jason` is gone from their `mix.exs`.
  - `Fresco.Canvas.to_json/1` still answers `{:ok, json}` or `{:error, exception}`; it rescues
    what `JSON.encode!/1` raises.
  - Leaf called Jason without declaring it. It now also asks for `mdex_native` itself, which
    mdex 0.16 no longer brings.
- These releases do not fix the `mix deps.get` failure of 3.14.0 by themselves: `mdex`, `req`,
  `swoosh` and `wax_` still need Jason. That is fixed in core 3.14.1, which drops its own
  optional `jason` line.
