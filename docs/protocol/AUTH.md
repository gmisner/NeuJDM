# Native authentication (issue #3)

Port of the upstream login in `src/jdmtool/downloader.py`. The full protocol map
is `UPSTREAM.md` in this folder (PR #20).

**Licensing:** the owner confirmed that Jeppesen will allow NeuJDM to act as a
third-party client (relayed by the project manager thread, 2026-12-30). No
written confirmation from Jeppesen is in this repository. This replaces the open
licensing decision noted in `UPSTREAM.md`.

**Still no live use:** signing in with a real account or sending authenticated
traffic needs a separate, explicit test plan. Nothing in the app or background
agent calls this code today, and tests use only fakes. Upstream's client
identification values are ported as they are; whether the confirmation covers
sending them is worth settling in that test plan.

## Interfaces

| Type | Job |
| --- | --- |
| `AuthService` | `signIn`, `verify`, `signOut`, `state(of:)`, all per `AccountNamespace` |
| `CredentialStore` / `KeychainCredentialStore` | one Keychain item per account UUID |
| `HTTPTransport` / `URLSessionTransport` | one ephemeral session per account |
| `ProtocolClient` | builds the request, classifies the response |

Callers decide whether an account is enabled (#4). Disabling one does not delete
anything; call `signOut` for that.

## Behavior

- The password is hashed on entry and not kept. The username and hash are stored
  only in the Keychain (device only, not synced), and only after the provider
  accepts them.
- A rejected stored credential is kept, and `verify` stops contacting the
  provider for it in that process. The result is not persisted, so each process
  (app, agent, or a restart) tries it once more.
- Outages, bad statuses and unreadable bodies never mark a credential rejected.
- A sign-in or sign-out supersedes calls for that account still in flight.
- Errors carry no URL, body or underlying error.
- Redirects are refused.

## Differences from upstream

- A response with no `login_valid` is `unreadableResponse`, not a bad login, so
  an error page cannot mark a good password as rejected.
- No `auth.json`.

## Limitations

- **The hash is the password.** It is unsalted MD5 with no expiry, and the
  protocol puts it in the URL query. TLS protects it on the wire, but the
  provider's logs, TLS-inspecting proxies and system network diagnostics can see
  it. NeuJDM cannot fix this.
- Server error codes, lockout, rate limits, cookies and `Date` skew tolerance are
  unverified. The response fixtures are synthetic.
- `URLSession` adds its own `User-Agent`; upstream sends none. Whether the server
  cares is unverified.
- The default data protection keychain needs a signed binary with a keychain
  entitlement, and sharing between app and agent needs an access group. Unsigned
  SwiftPM builds get `errSecMissingEntitlement` (-34018). Signing is #16. For
  development, `useDataProtectionKeychain: false` selects the file-based
  keychain, where the accessibility setting does not apply.
- Keychain writes are not coordinated across processes. A sign-out in the agent
  or app does not cancel a sign-in already in flight in the other one.
- Password strings are not zeroed in memory.
