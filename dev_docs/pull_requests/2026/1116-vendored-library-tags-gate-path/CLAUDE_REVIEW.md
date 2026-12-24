# PR #1116: Warn about stale vendored library tags; fix the access gate leaking publishing's internal path

**Author:** mdon · **State:** merged at `be5d83a6f` · **Reviewed:** 2026-12-23 by Claude, on `main` at `18732ee25`
(so with the follow-up `bcc0b8faf`)

**Verdict:** correct; no new findings and no code change.

- **Pipeline order.** `RouterDispatch.restore_path/2` in `phoenix_kit_publishing` reads
  only `conn.private` and writes only `request_path` and `path_info`. It needs nothing that
  `:browser` sets up, so running it first is safe, and it does nothing to a request the
  dispatcher did not rewrite. It is the only publishing scope that uses the pipeline.
- **Nonce.** `:phoenix_kit_auto_setup` still runs after `:browser`, so the second reading of
  the CSP nonce is unaffected.
- **Tag check.** The follow-up's `[\s]src` still matches a tag that spans lines and no
  longer matches `data-src`. The doctor now says "not checked" where it did not look.

The route order has no test in core, as the PR says: the block is generated only when
publishing is loaded. This review read the code and did not exercise it in a host. The
limits recorded in `MISTRAL_REVIEW.md` (masked warnings in the `with` chain, versioned
hand-kept file names) stand.

## Checks

The doctor's viewer library tests pass, as part of the run described in the #1115 review.
