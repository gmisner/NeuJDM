# NeuJDM test strategy and parity evidence

Status: initial strategy and scaffolding for issue #15. Native Swift core is not
present on this branch yet, so native contract tests are defined as fixtures and
pending hooks rather than speculative implementations. This document does not
authorize operational G5000 use or media writes.

Related: [ARCHITECTURE.md](ARCHITECTURE.md),
[PROJECT_MANAGER.md](PROJECT_MANAGER.md), issue #15, and the issue-owned
fixtures under `tests/parity/fixtures/`.

## Goals and non-goals

Goals:

- Define deterministic, offline, sanitized parity tests against the upstream
  Python reference now, before native interfaces are finalized.
- Pin explicit expected behavior for account isolation, policy enforcement,
  download integrity and failure handling where the architecture already states
  it, without duplicating native implementation in test scaffolding.
- Give native issues (#1, #3-#7) a ready fixture and oracle contract to consume
  in Swift tests.
- Define the macOS CI evidence and independent review required before issue #15
  can be considered complete.

Non-goals:

- No real Jeppesen credentials, authenticated network traffic, licensed content
  or real account identifiers.
- No SD card or other media writes, no G5000 operational support claims, and no
  transfer validation on avionics hardware. Those remain gated by #12/#14 and
  independent approval.
- No new native interface definitions; issues #1/#3/#4/#6/#7 own those. Any
  contract fixture marked `draft-for-*` must be reconciled with the owning issue.

## Test layers

| Layer | Purpose | Runs where | Status on this branch |
| --- | --- | --- | --- |
| L0 fixture hygiene | Manifest hashes, JSON/XML validity, banned secret markers, synthetic-only data | macOS CI + local | Implemented in `tests/parity/test_reference_parity.py` |
| L1 Python reference oracle | Pin upstream parsing, fingerprints, checksum vectors, staging and error behavior | macOS CI + local | Implemented; expected values in `tests/parity/expected/reference_oracle.json` |
| L2 contract matrix validation | Validate completeness and fail-closed shape of policy, isolation and integrity fixtures | macOS CI + local | Implemented as fixture validation; native evaluators pending #3/#4/#6/#7 |
| L3 native unit tests | Swift core consumes fixtures/oracle: parsing, account namespaces, policy, staging/atomic publish | macOS CI (`swift test` / Xcode) | Pending #1 and owning core issues |
| L4 native integration tests | Fake URL protocol/transport, Keychain mock or ephemeral test keychain, cross-process lock contention, scheduler retries | macOS CI | Pending #1/#3/#7/#9 |
| L5 gated hardware/validation | Representative non-operational media readback, transfer preview/confirmation, G5000 compatibility | Approved Mac + hardware, not general CI | Blocked by #12/#14; independent review required |

All automated tests are deterministic and offline. Network-facing reference
tests inject fake `requests` sessions and assert that no credential exists before
any request is attempted. Native tests must use an injected transport and must
not reach Jeppesen endpoints or require real Keychain items.

## Reference parity boundaries

What the Python oracle pins (native should match unless the architecture requires
stricter behavior):

- Service XML parsing for categories `1`, `10` (simple services) and `8`
  (grouped chart-view services), ignoring category `2` JDM self-update entries,
  and rejecting unsupported categories.
- Service fingerprint tuple `(unique_service_id, service_code, version)`,
  start/end date parsing (`%Y-%m-%d %H:%M:%S`), coverage aggregation for grouped
  chart services, media summaries, and download path layouts including SFF and
  OEM extras.
- Filename safety: empty filenames, `/`, `\` and `..` path components are
  rejected before a destination path is built.
- Checksum vectors for CRC32Q, SFX and `feat_unlk` on empty, `hello world` and
  the sanitized payload fixture.
- Download staging: write to `<name>.download`, verify CRC32 when declared,
  then rename to the final path; HTTP errors and declared-CRC mismatch never
  publish the final file.
- Failure behavior: missing credentials fail before network use; denied refresh
  does not overwrite an existing `services.xml`; failed login does not write the
  reference auth file.

Where native must intentionally diverge or be stricter:

- Python stores a global `auth.json` with a password hash and has no account
  namespaces. Native must use Keychain/account isolation and never place
  credentials, hashes, tokens or auth headers in JSON or logs.
- Python does not verify declared `file_size`; native must verify both size and
  checksum when available.
- Python leaves a `.download` staging file after CRC failure and cannot clean up
  after process interruption; native must remove or quarantine staged files and
  never publish a partial final artifact.
- Python has no policy model, scheduling, cross-process locks, transfer preview
  or media-write gate. Native must enforce the policy and integrity fixtures and
  fail closed on unknown or ambiguous cases.
- Python test fixtures keep upstream paths; account namespacing is a native
  requirement and is intentionally not modeled by the reference oracle.

## Sanitized fixture catalog

Root: `tests/parity/fixtures/`. `manifest.json` records size and SHA-256 for
every fixture file; L0 fails if any file changes without regenerating it.

| Fixture | Use |
| --- | --- |
| `services/services.xml` | Reference happy path: categories 10/1/8/2, SFF + OEM extras, chart grouping, media |
| `services/invalid-filename.xml`, `missing-file.xml`, `unsupported-category.xml` | Reference negative paths |
| `accounts/account-a/services.xml`, `accounts/account-b/services.xml` | Same service identity across two synthetic accounts; isolation contract and reference non-isolation evidence |
| `downloads/sample.bin` | Known length 42, CRC32 `0bb2c0d3`, SHA-256 `7438c92d...8dfc2` |
| `contracts/policy_cases.json` | Draft policy matrix (`draft-for-issue-6`) with fail-closed expectations |
| `contracts/account_isolation_cases.json` | Draft namespace/isolation requirements (`draft-for-issues-3-4-6`) |
| `contracts/download_integrity_cases.json` | Draft staging/publish/failure matrix (`draft-for-issue-7`) |

Sanitization rules: synthetic IDs/codes, `example.com` emails only, no real
domains/accounts/licenses, no password hashes or auth files, no binary vendor
payloads. Upstream Apache-2.0 license and notices remain at repository root.
Do not add captured real traffic or credentials to fixtures.

Regeneration commands from the repository root, after an intentional fixture
change:

```sh
PYTHONPATH=src python3 tests/parity/generate_manifest.py
PYTHONPATH=src python3 tests/parity/generate_oracle.py
```

Review the oracle diff against the reference behavior before committing it; a
change in the oracle is a parity change, not a routine snapshot update.

## Test matrices

Account isolation (native, issue #3/#4/#6):

- Each synthetic account UUID has disjoint namespaces: `credentials`, `session`,
  `metadata`, `downloads`, `history`, `logs`.
- Both account fixtures share `(200001, TESTSHARED, 2501)` and filename
  `shared_identity.zip`; native tests must prove account A cannot read,
  overwrite, publish into, or select account B's artifact.
- Auth failure for one account must not invalidate the other session.
- Deleting one account's data must not affect the other.
- Operations without explicit account context fail closed.
- Metadata and logs must contain no credential material; concurrent writers use
  cross-process lock plus atomic replacement.

Policy enforcement (native, issue #6):

- Matrix covers `automatic`, `manual_only`, `excluded`, `unknown` across
  scheduled download, user download and transfer commit, plus cached/bulk
  transfer for excluded services.
- Excluded blocks every download and transfer boundary including cached files
  and bulk actions.
- Unknown states/services and mixed-policy bundles fail closed; ambiguous
  service identity fails closed.
- Transfer requires explicit account selection; no per-aircraft overrides.

Download integrity and failure (native, issue #7):

- Verify matching size/CRC publishes atomically and removes staging files.
- Size mismatch, CRC mismatch, truncated stream, HTTP error, auth failure,
  interrupted stage and excluded service never create a final artifact; errors
  contain no credentials.
- Duplicate concurrent jobs deduplicate to one active download and one publish.
- Distinguish downloaded vs installed state and never delete media automatically.

When the owning interface lands, add Swift tests that read these fixtures and
`tests/parity/expected/reference_oracle.json` directly. Do not hardcode a second
copy of expected service/download values in Swift tests, and do not change this
issue's fixtures to mask a native failure without updating the owning issue.

## macOS CI evidence

Tests must run on macOS, not Linux-only. Required CI evidence for native work:

- GitHub Actions `macos-14` (Apple Silicon arm64) is the minimum required runner;
  an Intel `macos-13` or `xcodebuild` destination job is encouraged where
  practical. Record OS version, architecture and Swift/Xcode version.
- Python reference job on macOS with pinned Python/pytest and the minimal
  runtime dependencies (`platformdirs`, `psutil`, `requests`, `tqdm`; USB tests
  additionally need `libusb1`). Use the repository checkout and no credential
  secrets in the workflow.
- Exact commands and results are attached to the PR/issue as evidence, for
  example:
  - `PYTHONPATH=src python3 -m pytest -q` (full reference suite)
  - `PYTHONPATH=src python3 -m pytest -q tests/parity` (issue #15 fixtures/oracle)
  - `swift test` (or `xcodebuild test ...`) once the Swift package exists; record
    the scheme/package path and destination.
- Evidence must include commit SHA, runner image/arch, command, exit code and
  test count/summary. CI logs for fixture/oracle tests must show no network
  access to Jeppesen hosts and no real credential use; native keychain tests use
  mocks or an ephemeral test keychain.
- Artifacts such as test logs may be uploaded, but no secrets, auth headers or
  personal Keychain data may be collected. If a runner is unavailable, mark the
  check blocked/not run; do not substitute Linux evidence.

Required behavior evidence before closing #15: L0-L2 pass in the PR CI; native
L3/L4 tests exist and pass for whichever core interfaces have landed; remaining
gaps are listed explicitly as blocked on their owning issue. L5 remains outside
CI and cannot be claimed from automated tests.

## Independent review expectations

- A reviewer who did not author the change reviews the PR; safety, security,
  policy and integrity changes require an independent reviewer, and no
  safety-critical change self-merges.
- Reviewer verifies: sanitized fixtures/manifest, no real credentials or
  licensed data, oracle diff explained, fail-closed expectations preserved,
  Python divergence documented, macOS CI evidence present for the exact commit,
  and no media-write or G5000-operational claim.
- Contract fixtures marked `draft-for-*` must be reviewed with the owning issue
  before being treated as finalized acceptance tests.
- G5000 compatibility or transfer validation requires separate independent
  review and approved non-operational media; it is not satisfied by this test
  scaffolding.

## Current evidence, assumptions and blockers

Run locally on macOS (arm64) on the issue branch against the `main` base
(`be5cc21`), using a temporary virtual environment with `pytest`, `platformdirs`,
`psutil`, `requests`, `tqdm` and `libusb1`:

- Baseline reference suite before changes:
  `PYTHONPATH=src python3 -m pytest -q` -> 66 passed.
- Issue #15 parity suite after changes:
  `PYTHONPATH=src python3 -m pytest -q tests/parity` -> 12 passed.
- Output is quoted as observed; re-run and attach fresh results at the final
  commit before PR review.

Assumptions:

- `tests/parity` owns only issue #15 fixtures, oracle scaffolding and strategy.
- Native Swift package path, module names and transport/policy APIs are owned by
  #1/#3/#4/#6/#7; contract fixtures are drafts until reconciled with them.
- macOS CI workflow files are not added here to avoid conflicting ownership with
  scaffolding/packaging issues; macOS CI evidence is required by this document.

Blockers:

- No native Swift core/package exists on this branch, so L3/L4 native tests and
  real macOS CI run evidence are pending #1 and dependent issues.
- Policy, account isolation and download contracts are fixture-only drafts until
  #6, #4/#3 and #7 define interfaces.
- G5000 compatibility and transfer/media validation remain blocked on #12/#14
  and independent approval; no operational support is implied.

## Model routing and usage

Issue #15 is test scaffolding/documentation work. This thread ran on the
harness-selected model (`opencode/deepseek-v4.1-flash-free`, low reasoning
effort) per the routing policy for routine test scaffolding. Exposed token,
cost and telemetry usage: unknown (not exposed by this runtime).
