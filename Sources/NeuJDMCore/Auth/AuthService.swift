import Foundation

public enum SessionState: Equatable, Sendable {
    case signedOut
    /// A credential is stored but this process has not checked it.
    case unverified
    case verified
    /// The provider refused the stored credential. Sign in again to clear this.
    case rejected
}

/// Sign-in, verification and sign-out, kept separate for each account UUID.
///
/// A failure for one account never touches another. The latest sign-in or
/// sign-out for an account wins over calls still waiting on the network.
public actor AuthService {
    private let store: any CredentialStore
    private let client: ProtocolClient
    private let makeTransport: @Sendable (AccountNamespace) -> any HTTPTransport

    private var transports: [AccountNamespace: any HTTPTransport] = [:]
    private var generations: [AccountNamespace: Int] = [:]
    /// The last answer from the provider, tied to the credential it was for, so a
    /// change made by another process is not reported with a stale result.
    private var answers: [AccountNamespace: (credential: Credential, accepted: Bool)] = [:]

    public init(
        store: any CredentialStore,
        client: ProtocolClient = ProtocolClient(),
        makeTransport: @escaping @Sendable (AccountNamespace) -> any HTTPTransport = { _ in URLSessionTransport() }
    ) {
        self.store = store
        self.client = client
        self.makeTransport = makeTransport
    }

    public func state(of account: AccountNamespace) throws -> SessionState {
        guard let credential = try store.credential(for: account) else { return .signedOut }
        guard let answer = answers[account], answer.credential == credential else { return .unverified }
        return answer.accepted ? .verified : .rejected
    }

    /// Checks the password with the provider and stores the credential only if accepted.
    /// Any failure leaves what was stored before unchanged.
    public func signIn(_ account: AccountNamespace, username: String, password: String) async throws {
        let credential = try Credential(username: username, password: password)
        let generation = advance(account)

        // A new session, so no cookie carries over from an earlier user.
        let transport = makeTransport(account)
        do {
            try await client.verifyLogin(credential, using: transport)
            try checkStillCurrent(account, generation)
            try store.save(credential, for: account)
        } catch {
            transport.invalidate()
            throw error
        }
        transports.updateValue(transport, forKey: account)?.invalidate()
        answers[account] = (credential, true)
    }

    /// Checks the stored credential.
    ///
    /// After a rejection this throws `.rejected` without contacting the provider
    /// again, so a scheduler cannot retry its way into an account lockout. The
    /// credential is kept until the user signs in again or signs out.
    public func verify(_ account: AccountNamespace) async throws {
        guard let credential = try store.credential(for: account) else { throw AuthError.notSignedIn }
        if let answer = answers[account], answer.credential == credential, !answer.accepted {
            throw AuthError.rejected
        }

        let generation = generations[account, default: 0]
        let transport = transports[account] ?? makeTransport(account)
        transports[account] = transport

        do {
            try await client.verifyLogin(credential, using: transport)
        } catch {
            try checkStillCurrent(account, generation)
            if error as? AuthError == .rejected {
                answers[account] = (credential, false)
            }
            throw error
        }
        try checkStillCurrent(account, generation)
        answers[account] = (credential, true)
    }

    /// Ends the session and deletes the Keychain item.
    ///
    /// The session is dropped even if the delete throws; in that case the
    /// credential is still stored and the caller must report it.
    public func signOut(_ account: AccountNamespace) throws {
        _ = advance(account)
        transports.removeValue(forKey: account)?.invalidate()
        answers[account] = nil
        try store.deleteCredential(for: account)
    }

    private func advance(_ account: AccountNamespace) -> Int {
        generations[account, default: 0] += 1
        return generations[account, default: 0]
    }

    private func checkStillCurrent(_ account: AccountNamespace, _ generation: Int) throws {
        guard generations[account, default: 0] == generation else { throw AuthError.superseded }
        try Task.checkCancellation()
    }
}
