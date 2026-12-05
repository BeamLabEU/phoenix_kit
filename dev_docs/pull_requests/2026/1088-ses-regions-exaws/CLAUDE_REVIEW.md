# PR #1088 — Make SES, SQS, SNS and STS requests work in every SES region (Zurich, Malaysia and others)

**Author:** timujinne · **State:** merged as `6e2b01355` · **Reviewed:** 2026-12-05 at `f5d479417` (base `259161663`)

**Verdict:** the central claim holds: every one of the 32 listed regions gets the right host and
signing region for SES, SQS, SNS and STS. One thing should be fixed before the merge: on a host
set up for an instance role, typed keys are now signed with the role's key pair and no token, so
a request that used to work is always refused (finding 1). The rest can follow. Merge it together
with BeamLabEU/phoenix_kit_emails#64, as the author says (finding 5). Nothing was changed on the
contributor's branch.

Run in a scratch worktree at the PR head (own `deps` and `_build`, after `mix deps.get` for the
PR's lock): `MIX_ENV=test mix compile --warnings-as-errors`, `mix format --check-formatted` and
`mix credo --strict` on the 17 files are clean; `mix test test/phoenix_kit/aws
test/phoenix_kit/integrations/validators_test.exs
test/modules/storage/providers/s3_request_test.exs
test/phoenix_kit/integrations/key_store_s3_test.exs`: 356 tests and 4 doctests, 0 failures.
Dialyzer, `mix precommit` and the full suite were not run here. Nothing was checked against real
AWS.

## After the merge

The PR was merged as it stood and the findings were then fixed on `main`, with tests, in the
commit that carries this section. What was done with each:

| Finding | Outcome |
|---|---|
| 1. Instance-role host signs typed keys with the role's pair | **Fixed.** `Request.with_caller_keys/2` puts the caller's pair back after ExAws has resolved the config, and drops the token only then. A test stubs the metadata service and fails without the fix. |
| 2. IAM clause wrong outside the `aws` partition | **Fixed.** `config(:iam, _)` picks the endpoint and signing region by partition (`iam.amazonaws.com` / `us-east-1`, `iam.us-gov.amazonaws.com` / `us-gov-west-1`, `iam.cn-north-1.amazonaws.com.cn` / `cn-north-1`) and honours a string `config :ex_aws, :iam, host:`. #1091 now calls it. |
| 3. A `nil` key falls back to the server's credentials | **Left as it is.** It is the module's documented contract, tests pin it, core's callers check the pair before they call, and phoenix_kit_emails#64 was written against it. Changing it belongs with that package, not in a follow-up here. |
| 4. A tuple host for a region ExAws lacks became the `us-east-1` host | **Fixed.** A `{stub, template}` host is filled with the real region, a map host is read at the real region, and a region that is not shaped like one is refused before it reaches a hostname. |
| 5. Order of the two merges | **Still open, and it is now a release-order rule:** publish phoenix_kit_emails#64 before the core release that carries these four PRs, or the emails poller raises in the regions ExAws lacks. |
| 6. `CredentialsVerifier` message | **Fixed** (`Exception.message/1`; another exception shows its module only). |
| 6. `SESRegions` and regions it lacks | **Fixed** with `config :phoenix_kit, :ses_extra_regions` (see the #1089 review, finding 1). |
| 6. Fallback host suffix, the tripwire test | Left: no regression, and the tripwire is deliberate. |

The gate and the full suite for the tree with the fixes are in the #1091 review ("Verification").

One thing from the review itself: a reviewing agent sent one real `GetCallerIdentity` request with
a made-up key ID while reading this PR (AWS answered 403; no real key or data was involved).

## Findings

### 1. BUG - MEDIUM — typed keys on an instance-role host are signed with the role's keys, without its token

- **Where:** `lib/phoenix_kit/aws/request.ex`, `without_app_token/2` (lines 172–178).
- **Problem:** ExAws's README tells a host that runs under an instance role to configure
  `security_token: [{:system, "AWS_SESSION_TOKEN"}, :instance_role]`. `ExAws.Config.new/2` then
  resolves that entry to the role's three values and merges them over the caller's
  `access_key_id` and `secret_access_key` (`retrieve_runtime_config/1`, `Map.merge`). The PR
  removes only `:security_token` afterwards. What is left is the role's temporary key pair with no
  token.
- **Scenario:** such a host, IAM-user keys typed into the SES connection, any region. Before the
  PR the request was signed as the role, with its token: the wrong identity, but it worked where
  the role had the permission. At the PR head AWS refuses every request, so the connection check
  and Setup Infrastructure both fail. The description says explicit keys are "never replaced by
  the server's own credentials" and that the token rule is the one change in regions ExAws
  already knew; for this configuration neither holds.
- **Proof:** a probe with a fake HTTP client that answers the instance-metadata URLs, typed key
  `AKIATYPEDTYPEDTYPEDT`, rerun by me:

  ```
  at the PR head (Request.config): access_key_id: "ASIAROLEROLEROLEROLE", secret_access_key: "role-secret"
  request to https://email.eu-central-2.amazonaws.com/
    Credential=ASIAROLEROLEROLEROLE/20261205/eu-central-2/ses/aws4_request
    X-Amz-Security-Token header present: false
  ```

  The same in `eu-west-1`. A host with ExAws's default configuration (no `security_token` entry)
  is not affected: there the typed keys are used.
- **Suggested fix:** when both keys are given without a token, put them back after
  `ExAws.Config.new/2` as well as deleting the token:
  `config |> Map.delete(:security_token) |> Map.merge(Map.new(Keyword.take(opts, [:access_key_id, :secret_access_key])))`.
  Add a test with the `:instance_role` list form; the PR's token tests use a plain string.

### 2. BUG - MEDIUM (latent) — the IAM clause is wrong outside the `aws` partition, and nothing calls it

- **Where:** `lib/phoenix_kit/aws/request.ex`, `config(:iam, opts)` (lines 64–71).
- **Problem:** it always answers `iam.amazonaws.com`, signed for `us-east-1`. China's IAM is
  `iam.cn-north-1.amazonaws.com.cn` signed for `cn-north-1`, GovCloud's is
  `iam.us-gov.amazonaws.com` signed for `us-gov-west-1`; plain ExAws gets both right. The
  moduledoc says the module keeps what ExAws knows about China, which is not true for IAM. Two
  more gaps in the same clause: a host from `config :ex_aws, :iam` is ignored while its scheme and
  port are applied, and a tuple `:host` in the options is left as a raw tuple.
- **Reach:** no caller in this PR or in #1089. It ships with 32 generated tests.
- **Suggested fix:** leave `:iam` out until something uses it, or resolve its host through ExAws
  and sign for the partition's own region.

### 3. IMPROVEMENT - MEDIUM — a key that is `nil` falls back to the server's own credentials

- **Where:** `lib/phoenix_kit/aws/request.ex`, `without_nil_credentials/1` (lines 183–185).
- **Problem:** the moduledoc says so on purpose, and core's own callers check their keys first.
  The risk is in callers that build the options from a connection, as the emails follow-up does
  (`access_key_id: creds.access_key`): a connection whose key resolves to `nil` is then signed as
  the host. That is the very thing the PR prevents for a blank key, and plain ExAws refused it
  ("Required key: :secret_access_key is nil in config!").
- **Suggested fix:** treat only an absent key as "use the ambient ones". Leave a key that is
  present and `nil` in place, so ExAws refuses it.

### 4. IMPROVEMENT - MEDIUM — a tuple host for a region ExAws lacks becomes the `us-east-1` host

- **Where:** `lib/phoenix_kit/aws/request.ex`, `host_opts/3` and `with_region/3`.
- **Problem:** with `config :ex_aws, :sqs, host: {"$region", "sqs.$region.amazonaws.com"}`,
  `ap-southeast-5` resolves to `sqs.us-east-1.amazonaws.com`, signed for `ap-southeast-5`. The
  moduledoc documents it "as `S3Request` always did", and a test pins it. For S3 the host was a
  named third-party one; here the tuple exists to template the region, and the regions the PR is
  for are the ones that get the wrong endpoint.
- **Suggested fix:** substitute the checked region into the template before building the config,
  or refuse a tuple as the map host is refused.

### 5. IMPROVEMENT - MEDIUM — the order of the two merges matters

- With this PR alone, Setup Infrastructure succeeds in regions such as `ap-southeast-5` and
  creates real SNS, SQS and SES resources there, while a released `phoenix_kit_emails` still
  polls through `ExAws.request/2` and raises in those regions. Before, the setup failed before it
  created anything. The author says so; BeamLabEU/phoenix_kit_emails#64 is still open.
- That follow-up reaches `Request.config/2`, `Request.configured_region/2` and `Region.valid?/1`
  by feature detection. They are now a contract between two packages and their docs should say
  they are stable.

### 6. NITPICK

- **`SESRegions.list/0`** says "in AWS's documentation order"; the list is sorted by code with
  `us-*` first. Nothing in `lib/` uses the module yet, and `me-central-1`, absent from AWS's API
  endpoints table but present in its other SES tables, should stay typeable when the list later
  feeds the form.
- **The fallback host suffix** knows `.amazonaws.com` and `.amazonaws.com.cn` only.
  `Region.valid?/1` names `eusc-de-east-1` as a valid shape, and that partition has its own
  suffix. No regression: the validator hardcoded `.amazonaws.com` before.
- **`CredentialsVerifier`'s bad-region message is inspected twice**
  (`"Failed to create AWS configuration: \"Failed to create config: %ArgumentError{…}\""`). It
  carries no credential. `Exception.message/1` would read better.
- **The tripwire test** in `request_test.exs` asserts that ExAws raises for `eu-central-2` and
  `ap-southeast-5`. It is deliberate and commented; it will fail on the ex_aws release that adds
  those regions.

## Checked, fine

- **Hosts and signing regions.** A loop over the 32 regions and the four services gave
  `email|sqs|sns|sts.<region>.amazonaws.com` with `config.region == region` for all 128 pairs; 42
  of them take the new fallback. STS is regional everywhere. GovCloud and both China regions
  resolve correctly through `Request` for the four services.
- **The region list** equals the 32 commercial rows of AWS's "Service API endpoints" table as
  fetched on 2026-12-05.
- **A region cannot inject a host.** `""`, `" eu-west-1"`, `"eu-west-1\n"`,
  `"us-east-1.evil.com"`, `"eu-west-1@evil.com"`, `"eu-west-1/../x"` and `"x.evil.com:8443#"` all
  raise `ArgumentError` naming the region only, before a host is built; the validator and
  `InfrastructureSetup.run/1` refuse them with a message and send nothing.
- **Every call site moved.** No `ExAws.request` is left in `lib/`.
- **No credential in a log or an error.** Each of the nine setup steps was failed in turn, and
  the validator and the verifier were run against a raising client, an exiting client, a 500 and
  a 403: neither the captured log nor any returned reason held the key id or the secret.
- **Error shape.** The new `{:error, "validation", reason}` of `InfrastructureSetup.run/1` is
  handled by the emails caller's existing `{:error, step, reason}` clause.
- **ExAws 2.4.0**, the floor of `~> 2.4`, has the same `Defaults.host/2` and
  `retrieve_runtime_value/2` the module leans on.
- **`AwsHttpRecorder`** is used only from `async: false` files and restores the previous client.
