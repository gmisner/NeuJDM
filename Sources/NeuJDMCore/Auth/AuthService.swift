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
/// A failure for one account never touches another. Calls overlap while waiting on
/// the network, so a result is recorded only if nothing newer has replaced it:
/// the latest sign-in wins, and a successful sign-in or a sign-out makes older
/// verifications stale.
public actor AuthService {
    private struct Operation {
        let isSignIn: Bool
        let transport: any HTTPTransport
        let task: Task<Void, any Error>

        func cancel() {
            task.cancel()
            transport.invalidate()
        }
    }

    private let store: any CredentialStore
    private let client: ProtocolClient
    private let makeTransport: @Sendable (AccountNamespace) -> any HTTPTransport

    private var transports: [AccountNamespace: any HTTPTransport] = [:]
    /// The last answer from the provider, tied to the credential it was for, so a
    /// change made by another process is not reported with a stale result.
    private var answers: [AccountNamespace: (credential: Credential, accepted: Bool)] = [:]

    /// Every sign-in and verification that has not finished, superseded ones included.
    private var running: [AccountNamespace: [Int: Operation]] = [:]
    /// The verification that later callers join instead of sending their own.
    private var currentCheck: [AccountNamespace: (id: Int, credential: Credential)] = [:]
    private var lastID = 0
    /// The sign-in allowed to store its credential. Changed by sign-in and sign-out.
    private var latestSignIn: [AccountNamespace: Int] = [:]
    /// Changes when the stored session is replaced or removed.
    private var epochs: [AccountNamespace: Int] = [:]
    /// Callers waiting on the current verification. Tests use it to order events.
    private(set) var verifyWaiters: [AccountNamespace: Int] = [:]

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
        let id = nextID()
        latestSignIn[account] = id
        cancel(account) { $0.isSignIn }

        // A new session, so no cookie carries over from an earlier user.
        let transport = makeTransport(account)
        let task = Task {
            defer { running[account]?[id] = nil }
            try await performSignIn(account, credential, transport, id)
        }
        running[account, default: [:]][id] = Operation(isSignIn: true, transport: transport, task: task)

        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Checks the stored credential.
    ///
    /// Calls that overlap share one request and its result. Cancelling one caller
    /// does not cancel that request for the others.
    ///
    /// After a rejection this throws `.rejected` without contacting the provider
    /// again, so a scheduler cannot retry its way into an account lockout. The
    /// credential is kept until the user signs in again or signs out.
    public func verify(_ account: AccountNamespace) async throws {
        guard let credential = try store.credential(for: account) else { throw AuthError.notSignedIn }
        if let answer = answers[account], answer.credential == credential, !answer.accepted {
            throw AuthError.rejected
        }

        let task: Task<Void, any Error>
        if let check = currentCheck[account], check.credential == credential,
           let operation = running[account]?[check.id] {
            task = operation.task
        } else {
            let id = nextID()
            let epoch = epochs[account, default: 0]
            let transport = transports[account] ?? makeTransport(account)
            transports[account] = transport
            task = Task {
                defer {
                    running[account]?[id] = nil
                    if currentCheck[account]?.id == id {
                        currentCheck[account] = nil
                        verifyWaiters[account] = nil
                    }
                }
                try await performVerify(account, credential, transport, epoch)
            }
            running[account, default: [:]][id] = Operation(isSignIn: false, transport: transport, task: task)
            currentCheck[account] = (id, credential)
            verifyWaiters[account] = nil
        }

        verifyWaiters[account, default: 0] += 1
        let result = await task.result
        try Task.checkCancellation()
        try result.get()
    }

    /// Ends the session and deletes the Keychain item.
    ///
    /// Sign-ins and verifications in flight are cancelled, and this returns only
    /// after they have finished. The session is dropped even if the delete throws;
    /// in that case the credential is still stored and the caller must report it.
    public func signOut(_ account: AccountNamespace) async throws {
        latestSignIn[account] = nextID()
        epochs[account, default: 0] += 1
        let pending = running[account].map { Array($0.values) } ?? []
        cancel(account) { _ in true }
        transports.removeValue(forKey: account)?.invalidate()
        answers[account] = nil

        // Delete before suspending, so a sign-in started while waiting is not undone.
        let deletion = Result { try store.deleteCredential(for: account) }
        for operation in pending {
            _ = await operation.task.result
        }
        try deletion.get()
    }

    private func performSignIn(
        _ account: AccountNamespace,
        _ credential: Credential,
        _ transport: any HTTPTransport,
        _ id: Int
    ) async throws {
        do {
            try requireLatestSignIn(account, id)
            try await client.verifyLogin(credential, using: transport)
            try requireLatestSignIn(account, id)
            try store.save(credential, for: account)
        } catch {
            transport.invalidate()
            guard latestSignIn[account] == id else { throw AuthError.superseded }
            throw error
        }

        // No suspension since the save, so the session changes as one step.
        epochs[account, default: 0] += 1
        cancel(account) { !$0.isSignIn }
        transports.updateValue(transport, forKey: account)?.invalidate()
        answers[account] = (credential, true)
    }

    private func performVerify(
        _ account: AccountNamespace,
        _ credential: Credential,
        _ transport: any HTTPTransport,
        _ epoch: Int
    ) async throws {
        guard epochs[account, default: 0] == epoch else { throw AuthError.superseded }
        let result: Result<Void, any Error>
        do {
            try await client.verifyLogin(credential, using: transport)
            result = .success(())
        } catch {
            result = .failure(error)
        }

        // The store is read again because another process may have changed it.
        guard epochs[account, default: 0] == epoch, try store.credential(for: account) == credential else {
            throw AuthError.superseded
        }
        switch result {
        case .success:
            answers[account] = (credential, true)
        case .failure(let error):
            if error as? AuthError == .rejected {
                answers[account] = (credential, false)
            }
            throw error
        }
    }

    private func requireLatestSignIn(_ account: AccountNamespace, _ id: Int) throws {
        guard latestSignIn[account] == id else { throw AuthError.superseded }
        try Task.checkCancellation()
    }

    /// Cancels matching operations. Each removes itself from `running` when it ends.
    private func cancel(_ account: AccountNamespace, where matches: (Operation) -> Bool) {
        for operation in (running[account] ?? [:]).values where matches(operation) {
            operation.cancel()
        }
        if running[account]?.values.contains(where: { !$0.isSignIn && matches($0) }) == true {
            currentCheck[account] = nil
        }
    }

    private func nextID() -> Int {
        lastID += 1
        return lastID
    }
}
