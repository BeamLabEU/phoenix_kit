# PR #1088 — Make SES, SQS, SNS and STS requests work in every SES region

**Author:** timujinne · **State:** merged at `6e2b01355` · **Reviewed:** 2026-12-22 by Mistral Vibe
(at HEAD, which includes the follow-up extensions of #1089–#1091)

**Verdict:** the neutral-region trick is sound and well pinned (the tripwire tests in
`request_test.exs` fail when ExAws closes the gaps `Request` leans on). One real bug found
and fixed: the DNS suffix of a partition other than China's was never considered, so regions
the code explicitly accepts got a host that does not resolve.

## Findings

### 1. BUG - MEDIUM — host builders knew only the China suffix; sovereign-cloud and isolated-partition regions got a non-resolving host
- **Where:** `lib/phoenix_kit/aws/request.ex` (`dns_suffix/1`, now removed),
  `lib/phoenix_kit/integrations/validators.ex` (`bedrock_host/1`,
  `object_storage_default_host/1`), `lib/modules/storage/providers/s3.ex` (`aws_public_url/2`)
- **Problem:** every hand-rolled host builder special-cased `"cn-" <> _` and used
  `.amazonaws.com` for everything else. But `PhoenixKit.AWS.Region.valid?/1` deliberately
  accepts 2–4-letter prefixes — `eusc-de-east-1` is pinned as *valid* in
  `region_test.exs` and `validators_test.exs` — and `Region.partition/1` (added by the
  follow-up PRs) knows the `aws-eusc`, `aws-iso`, `aws-iso-b`, `aws-iso-f` and `aws-iso-e`
  partitions. A person typing `eusc-de-east-1` into the SES connection form passes the
  shape guard, and the probe then went to `email.eusc-de-east-1.amazonaws.com`, which does
  not exist (the sovereign cloud answers on `amazonaws.eu`; the isolated partitions on
  `c2s.ic.gov`, `sc2s.sgov.gov`, `csp.hci.ic.gov`, `cloud.adc-e.uk`). A correctly
  configured connection in those partitions read as "Could not reach AWS SES" /
  "could not reach Bedrock" / a broken public URL.
- **Fix applied:** one source of truth — `PhoenixKit.AWS.Region.dns_suffix/1`, derived from
  `partition/1` so the two cannot drift (doctests pin all seven partitions). `Request`'s
  private `dns_suffix/1` was deleted and `default_host/2` uses the shared function;
  `bedrock_host/1`, `object_storage_default_host/1` and `S3.aws_public_url/2` now build on
  it too. GovCloud keeps `.amazonaws.com` (its suffix really is the commercial one).
- **Tests:** `region_test.exs` ("dns_suffix/1 follows the partition"), `request_test.exs`
  ("a region of a partition ExAws lacks gets that partition's DNS suffix", all four
  services × five regions), `validators_test.exs` (bedrock_host sovereign/iso cases),
  `s3_endpoint_test.exs` (public URL for `eusc-de-east-1` and `cn-north-1`).

### 2. IMPROVEMENT - MEDIUM (recorded, not fixed) — `aws_standard_host?/2` still matches only commercial/China S3 hosts
- **Where:** `lib/modules/storage/integration_credentials.ex` (`aws_standard_host?/2`)
- **Problem:** the "blank AWS endpoint" detection lists `s3.<region>.amazonaws.com`,
  `s3.dualstack.<region>.amazonaws.com`, `s3-<region>.amazonaws.com` and the global host.
  An eusc/iso S3 host is not recognized as the standard endpoint, so the form would not
  offer the blank form for it. Left alone deliberately: this is a form-behavior heuristic
  in the storage module, and widening the list changes what the bucket form stores — it
  wants a decision with the storage screens in front of it, not a drive-by edit.

## Checked, fine

- **The ExAws gap and the remedy.** `ExAws.Config.Defaults.host/2` raises `RuntimeError`
  for an AWS-shaped region its table lacks and returns `nil` for any other shape (verified
  against `deps/ex_aws` 2.8.3: the partition regexes have no `il`/`mx`/`eusc`/iso prefixes).
  `Request` rescues exactly `RuntimeError`, and the tripwire tests name the ExAws version
  they pin. The reliance on undocumented `Defaults.host/2` is documented in the code.
- **IAM in a non-commercial partition.** `config(:iam, ...)` maps any non-`cn-`/non-`us-gov-`
  region to `iam.amazonaws.com` signed for `us-east-1`, which would be wrong for eusc/iso —
  but both call sites refuse non-commercial regions first (`IamProvisioner` via
  `Region.commercial?/1`, `ses_provision_state.ex` the same), so the wrong branch is
  unreachable today. Recorded here so a future IAM caller knows to ask `commercial?/1`.
- **Credential hygiene.** `with_caller_keys/2` puts the caller's pair back over an
  instance-role resolution from `config :ex_aws` and drops a foreign session token;
  `without_nil_credentials/1` keeps an unset credential from overriding ExAws's own
  resolution; `config/2`'s catch-all raises `ArgumentError` naming the service only, so a
  `FunctionClauseError` message never leaks `opts` (credentials) into a log.
- **`CredentialsVerifier`** rescues the `ArgumentError` into
  `{:error, :configuration_error, message}` naming the region only; anything else is named
  by its module, not by its message.
- **`aws_ses/1`** trims the region and refuses a malformed one before it becomes a
  hostname; the old `$`-anchored regex (which accepted a trailing newline) is now `\z` in
  `Region.valid?/1`.
- **`InfrastructureSetup`** validates credentials and region before the first request; a
  caller-passed blank key is refused rather than silently falling through to ambient
  credentials, and the settings key stays a literal at the `Settings.get_setting/1` call
  for the secret-key perimeter scan.
- **`S3Request`'s refactor** onto `Request.with_region/3` + `configured_region/2` preserves
  the old resolution order (opts → `config :ex_aws, :s3` → `config :ex_aws` → `us-east-1`).
- **Tests at HEAD:** `mix test test/phoenix_kit/aws/` (377 tests) and the validators and
  S3 provider suites all pass; `mix compile --warnings-as-errors` and
  `mix credo --strict` clean on the touched files.
