# Download engine (issue #7)

`NeuJDMDownload` stages, verifies and publishes downloads. It depends on
`NeuJDMCore` only for `AccountNamespace`. It has no network transport and is not
wired into the app or the background agent yet.

## Fixture demo

**The demo is not G5000-compatible operational data.** Its payload is a few lines
of synthetic text. Do not copy it to avionics media. It makes no Jeppesen calls,
reads no credentials and writes no media.

On macOS 14+ with Swift 6, from the repository root:

```sh
swift run NeuJDMFixtureDemo
```

It prints a new temporary output directory, publishes the fixture there, compares
the published bytes, then shows that an unknown service is denied and a truncated
transfer never becomes ready. It exits nonzero if any check fails.

## Seams the caller must supply

| Seam | Contract |
| --- | --- |
| `DownloadTransport` | Writes the whole payload into a `DownloadSink`. Throws `DownloadTransportError.transient` to allow a retry. |
| `DownloadAuthorizer` | Returns `allow`, `deny` or `unknown`. Only `allow` permits. There is no default. |

The authorizer is asked on entry, before each attempt, before publishing and
before a cached file is returned. It combines entitlement (#5) and account policy
(#6), which are not integrated here.

## Behavior

- Bytes are written to `staging/`, checked for exact size and SHA-256 by reading
  them back, then renamed into `downloads/<account>/<key>/`.
- Lookups verify size and hash again, so a damaged file is not reported ready.
- Transient transport errors and integrity mismatches are retried, 3 attempts by
  default and 10 at most. Each attempt starts from byte zero. No resume.
- Identical requests share one transfer. A lock file serializes engines and
  processes that use the same root.
- Cancelling one caller leaves the transfer running for the others. Cancelling
  the last one cancels it and removes the staged bytes.

## Open before production use

- Upstream `jdmtool` supplies a CRC32 and a file size for databases, not SHA-256.
  This engine requires SHA-256, so a real integration needs either a trusted
  SHA-256 source or a reviewed decision to add CRC32 checking.
- A `URLSession` transport, its error classification and its redirect and
  credential handling.
- The authorizer backed by discovery and policy.
- A media transfer step must check policy and integrity again.
- No retention or cleanup of old downloads. A crash can leave one partial file per
  download key, which the next attempt for that key removes.
