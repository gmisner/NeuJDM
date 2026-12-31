# Native authentication (issue #3)

Port of the upstream login in `src/jdmtool/downloader.py`. The full protocol map
is `UPSTREAM.md` in this folder (PR #20).

**Licensing (owner statements, relayed by the project manager thread):** the
owner has confirmed third-party client permission. The license scope is a
Jeppesen subscription for one specific aircraft, covering ChartView, terrain,
SafeTaxi, airport data, navigation data and obstacles. The aircraft identifier
is left out because this repository is public. No written confirmation from
Jeppesen is in this repository. The permission does not extend past that scope.

A license scope says nothing about G5000 compatibility. No database type,
including ChartView, is validated for the G5000; that is separate work (#12).

**No live testing is authorized.** No live sign-in and no entitlement or other
authenticated traffic without a separate, explicit test plan, which should also
settle whether sending upstream's client identification values is covered.
Upstream identifies itself as the official Windows JDM client. Nothing in the app
or background agent calls this code today, and tests use only fakes.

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
- Overlapping calls for one account: the latest sign-in wins; a successful
  sign-in or a sign-out makes older verifications stale (`superseded`), while a
  failed sign-in does not; overlapping verifications share one request.
- `signOut` cancels sign-ins and verifications in flight and returns only after
  they finish.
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
