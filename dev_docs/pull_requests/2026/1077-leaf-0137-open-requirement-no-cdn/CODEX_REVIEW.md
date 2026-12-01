# Review of PR #1077

**BUG - MEDIUM.** After a failed vendor load, another component could supply `window.Sortable`. The next grid then took the already-loaded branch and initialized only itself. Earlier mounted grids stayed disabled, and queued callbacks retained destroyed hooks until a successful retry.

Both successful paths now initialize all waiting grids. Destroying a hook removes it from the waiting set. The delayed initializer still checks the hook and element after the DOM update. A regression test rejects the first load, supplies Sortable externally, and confirms that both live grids initialize in order.

The guide merge preserves same-origin library loading. Release notes still need to cover the Leaf 0.13.7 floor on the 0.13 branch, the retired CDN fallback setting, and replacement of older host-owned Sortable hook copies.

The four Sortable grid tests passed. The targeted ExUnit run included the vendoring and CDN pin checks.
