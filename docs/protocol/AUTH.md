# Native authentication (issue #3)

Port of the upstream login in `src/jdmtool/downloader.py`. The full protocol map
is `UPSTREAM.md` in this folder (PR #20).

**Licensing: confirmation pending, not cleared.** Upstream identifies itself as
the official Windows JDM client. The owner will confirm whether this use is
permitted for the specific Jeppesen subscription and aircraft data. No
confirmation has arrived yet.

**Not for live use:** until that specific confirmation arrives, there is no live
sign-in and no entitlement or other authenticated traffic. After it, live use
still needs a separate, explicit test plan, which should also settle whether
sending upstream's client identification values is covered. Nothing in the app or
background agent calls this code today, and tests use only fakes.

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
