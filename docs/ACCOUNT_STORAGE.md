# Account storage contract

The app and background agent construct an `AccountRegistry(root:)` with the same private local application data directory. Registration assigns a fresh `AccountNamespace` UUID. Display names can repeat and change. `accounts()` returns a result per UUID so callers can surface damaged records and continue with healthy accounts. Registration starts enabled by default. Use `updateAccount(in:)` to rename, disable, or re-enable an account. Disabling retains its state.

Each account uses the following files under `accounts/<lowercase UUID>/`.

| File | Purpose |
| --- | --- |
| `account.json` | Display name and enabled state |
| `discovery-cache.json` | Rebuildable, sanitized discovery metadata owned by #5 |
| `service-policies.json` | Durable per-service policy decisions owned by #6 |
| `.lock` | Stable advisory lock file shared by all operations for this account |

Each JSON document includes a format version, its owning namespace, and its expected filename. Reads and writes use the same per-account lock, and writes atomically replace the document. All writers must use the registry and keep the lock files in place. Mutations are synchronous and apply to a single document. Keep edit closures short, with filesystem and network work outside them. Enumerating accounts may race with registration. Consumers should recheck eligibility at the boundary where work starts.

## Authentication (#3)

Pass `Account.namespace` to #3's session and credential APIs. Read `account.settings.isEnabled` before starting account work and handle authentication errors for the affected UUID. Account settings and state payloads contain only nonsecret data. Keychain and session storage belong to #3. Disabling an account only changes its enabled setting. Credential deletion is a separate explicit operation.

## Discovery (#5)

Define one Codable discovery payload and use `state(_:for:in:)` and `updateState(_:for:in:_:)` with `.discoveryCache`. Persist sanitized service identity, dates and metadata. Keep authentication values, tokens, and signed URLs out of the payload. A missing document returns nil. A corrupt document throws and can be discarded with `clearDiscoveryCache(in:)` before rebuilding. Fetch and parse outside the lock, then use the mutation's current value to reconcile if discovery runs concurrently.

## Policy (#6)

Define one Codable policy payload keyed by the stable service identity from #5. Use `.servicePolicies` with the same state methods. Missing, unreadable or unsupported policy data must fail closed at download and transfer, including when a file is already cached. A cache refresh or reset leaves policy decisions in place. State reads and updates require an enabled account.

## Recovery

Unreadable JSON, namespace or filename mismatches, and unsupported format versions surface as storage errors. Ordinary edits preserve the existing bytes in those cases. For a damaged account record or policy document, stop both processes and restore a known-good backup for that UUID. Keep the original UUID and lock file in place.
