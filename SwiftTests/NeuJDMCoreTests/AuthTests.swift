import Foundation
import Security
import XCTest
@testable import NeuJDMCore

// Everything here is fake. No test reaches the network.

private let accountA = AccountNamespace(accountID: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!)
private let accountB = AccountNamespace(accountID: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!)

private func xml(_ loginValid: String) -> Data {
    Data("<?xml version=\"1.0\"?><verifylogin><login_valid>\(loginValid)</login_valid></verifylogin>".utf8)
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func with<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class FakeTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (body: Data, status: Int)
    let requests = Locked<[URLRequest]>([])
    let invalidated = Locked(false)
    private let handler: Handler

    init(_ handler: @escaping Handler) { self.handler = handler }

    static func answering(_ body: Data, status: Int = 200) -> FakeTransport {
        FakeTransport { _ in (body, status) }
    }

    func send(_ request: URLRequest) async throws -> (body: Data, status: Int) {
        requests.with { $0.append(request) }
        return try await handler(request)
    }

    func invalidate() { invalidated.with { $0 = true } }
}

private final class FakeKeychain: KeychainClient {
    let items = Locked<[String: Data]>([:])
    let queries = Locked<[[String: String]]>([])
    let failure = Locked<OSStatus?>(nil)

    private func key(_ query: [String: Any]) -> String {
        "\(query[kSecAttrService as String]!)/\(query[kSecAttrAccount as String]!)"
    }

    private func record(_ query: [String: Any]) {
        let copy = query.mapValues { "\($0)" }
        queries.with { $0.append(copy) }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        record(attributes)
        if let status = failure.with({ $0 }) { return status }
        let key = key(attributes)
        let data = attributes[kSecValueData as String] as! Data
        return items.with {
            if $0[key] != nil { return errSecDuplicateItem }
            $0[key] = data
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        record(query)
        if let status = failure.with({ $0 }) { return status }
        let key = key(query)
        let data = attributes[kSecValueData as String] as! Data
        return items.with {
            if $0[key] == nil { return errSecItemNotFound }
            $0[key] = data
            return errSecSuccess
        }
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        record(query)
        if let status = failure.with({ $0 }) { return (status, nil) }
        let key = key(query)
        return items.with { items in
            items[key].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        record(query)
        if let status = failure.with({ $0 }) { return status }
        let key = key(query)
        return items.with { $0.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess }
    }
}

private func makeStore(_ keychain: FakeKeychain, dataProtection: Bool = true) -> KeychainCredentialStore {
    KeychainCredentialStore(
        service: "test", accessGroup: nil, useDataProtectionKeychain: dataProtection, keychain: keychain
    )
}

private func makeService(_ keychain: FakeKeychain, _ transport: FakeTransport) -> AuthService {
    AuthService(store: makeStore(keychain), makeTransport: { _ in transport })
}

private func assertThrows(
    _ expected: AuthError,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? AuthError, expected, file: file, line: line)
    }
}

final class ProtocolClientTests: XCTestCase {
    // Vectors from the synthetic requests.json in PR #20.
    func testPasswordHashDateAndCovCheckMatchUpstreamVectors() throws {
        let credential = try Credential(username: "pilot@example.invalid", password: "example-password")
        XCTAssertEqual(credential.passwordHash, "zEQ27/FJupdhqqwHs2Ng6g==")

        let client = ProtocolClient(now: { Date(timeIntervalSince1970: 1_767_323_045) })
        let request = client.request(path: "verifylogin.php", credential: credential)

        XCTAssertEqual(request.value(forHTTPHeaderField: "Date"), "Fri Jan 02 03:04:05 2026")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://jsum.jeppesen.com/jsum/verifylogin.php?username=pilot%40example.invalid"
                + "&pwhash=zEQ27%2FFJupdhqqwHs2Ng6g%3D%3D&jdam_version=3.16.0.2&client_type=jdmx_win"
                + "&cov_check=6c7483449035574132ce9123ca4b2e7a"
        )
    }

    func testQueryValuesCannotInjectParametersOrLosePlus() {
        let credential = Credential(username: "a+b&c=d e", passwordHash: "x+y")
        let query = ProtocolClient().request(path: "p", credential: credential).url!.query(percentEncoded: true)!
        XCTAssertTrue(query.hasPrefix("username=a%2Bb%26c%3Dd%20e&pwhash=x%2By&"), "unexpected encoding")
    }

    func testResponsesMapToDistinctResults() async throws {
        let credential = try Credential(username: "user", password: "fake")
        let cases: [(Data, Int, AuthError)] = [
            (xml("FALSE"), 200, .rejected),
            (xml("true"), 200, .rejected),
            (xml("TRUE"), 500, .badStatus(500)),
            (xml("TRUE"), 302, .badStatus(302)),
            (Data("<html><body>oops".utf8), 200, .unreadableResponse),
            (Data("<verifylogin/>".utf8), 200, .unreadableResponse),
            (Data("<r><nested><login_valid>TRUE</login_valid></nested></r>".utf8), 200, .unreadableResponse),
        ]
        for (body, status, expected) in cases {
            await assertThrows(expected) {
                try await ProtocolClient().verifyLogin(credential, using: FakeTransport.answering(body, status: status))
            }
        }
        try await ProtocolClient().verifyLogin(credential, using: FakeTransport.answering(xml("TRUE")))
    }

    func testTransportErrorsDropTheURL() async throws {
        let credential = try Credential(username: "secret-user", password: "fake")
        let transport = FakeTransport { request in
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: request.url!])
        }
        do {
            try await ProtocolClient().verifyLogin(credential, using: transport)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? AuthError, .transport(.timedOut))
            XCTAssertFalse(String(reflecting: error).contains("secret-user"))
        }
    }

    func testCredentialIsRedacted() throws {
        let credential = try Credential(username: "secret-user", password: "secret-password")
        var dumped = ""
        dump(credential, to: &dumped)
        for text in ["\(credential)", String(reflecting: credential), dumped] {
            XCTAssertFalse(text.contains("secret-user"))
            XCTAssertFalse(text.contains(credential.passwordHash))
        }
    }

    func testEmptyInputIsRejectedLocally() {
        XCTAssertThrowsError(try Credential(username: "", password: "x"))
        XCTAssertThrowsError(try Credential(username: "x", password: ""))
    }
}

final class KeychainCredentialStoreTests: XCTestCase {
    func testSaveReadOverwriteDeletePerAccount() throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        let first = Credential(username: "a", passwordHash: "1")
        let second = Credential(username: "a", passwordHash: "2")
        let other = Credential(username: "b", passwordHash: "3")

        XCTAssertNil(try store.credential(for: accountA))
        try store.save(first, for: accountA)
        try store.save(other, for: accountB)
        try store.save(second, for: accountA)
        XCTAssertEqual(try store.credential(for: accountA), second)

        try store.deleteCredential(for: accountA)
        try store.deleteCredential(for: accountA)
        XCTAssertNil(try store.credential(for: accountA))
        XCTAssertEqual(try store.credential(for: accountB), other)
    }

    func testQueriesAreScopedAndDeviceOnly() throws {
        let keychain = FakeKeychain()
        try makeStore(keychain).save(Credential(username: "a", passwordHash: "1"), for: accountA)

        let added = keychain.queries.with { $0.last! }
        XCTAssertEqual(added[kSecAttrAccount as String], accountA.directoryName)
        XCTAssertEqual(added[kSecAttrService as String], "test")
        XCTAssertNotNil(added[kSecUseDataProtectionKeychain as String])
        XCTAssertEqual(
            added[kSecAttrAccessible as String],
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertNil(added[kSecAttrSynchronizable as String])
    }

    func testKeychainFailuresAndCorruptItemsThrow() async {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        keychain.items.with { $0["test/\(accountA.directoryName)"] = Data("garbage".utf8) }
        await assertThrows(.keychain(errSecDecode)) { _ = try store.credential(for: accountA) }

        keychain.failure.with { $0 = errSecInteractionNotAllowed }
        let failure = AuthError.keychain(errSecInteractionNotAllowed)
        await assertThrows(failure) { _ = try store.credential(for: accountA) }
        await assertThrows(failure) { try store.save(Credential(username: "a", passwordHash: "1"), for: accountA) }
        await assertThrows(failure) { try store.deleteCredential(for: accountA) }
    }

    /// Touches the real login keychain with a fake item, so it only runs on request:
    /// `NEUJDM_KEYCHAIN_TESTS=1 swift test`
    func testRealFileKeychainRoundTrip() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NEUJDM_KEYCHAIN_TESTS"] == "1")
        let store = KeychainCredentialStore(
            service: "com.neujdm.test.\(UUID().uuidString)", useDataProtectionKeychain: false
        )
        let account = AccountNamespace(accountID: UUID())
        defer { try? store.deleteCredential(for: account) }

        try store.save(Credential(username: "fake", passwordHash: "1"), for: account)
        try store.save(Credential(username: "fake", passwordHash: "2"), for: account)
        XCTAssertEqual(try store.credential(for: account), Credential(username: "fake", passwordHash: "2"))
        try store.deleteCredential(for: account)
        XCTAssertNil(try store.credential(for: account))
    }
}

final class AuthServiceTests: XCTestCase {
    func testSignInStoresOnlyOnSuccessAndSignOutDeletes() async throws {
        let keychain = FakeKeychain()
        let answer = Locked(xml("FALSE"))
        let transport = FakeTransport { _ in (answer.with { $0 }, 200) }
        let service = makeService(keychain, transport)

        await assertThrows(.rejected) { try await service.signIn(accountA, username: "u", password: "fake") }
        XCTAssertTrue(keychain.items.with { $0.isEmpty })

        answer.with { $0 = xml("TRUE") }
        try await service.signIn(accountA, username: "u", password: "fake")
        var state = try await service.state(of: accountA)
        XCTAssertEqual(state, .verified)
        state = try await service.state(of: accountB)
        XCTAssertEqual(state, .signedOut)

        // A failed attempt to change the password keeps the working one.
        answer.with { $0 = xml("FALSE") }
        await assertThrows(.rejected) { try await service.signIn(accountA, username: "u", password: "wrong") }
        state = try await service.state(of: accountA)
        XCTAssertEqual(state, .verified)

        try await service.signOut(accountA)
        XCTAssertTrue(transport.invalidated.with { $0 })
        XCTAssertTrue(keychain.items.with { $0.isEmpty })
        await assertThrows(.notSignedIn) { try await service.verify(accountA) }
    }

    func testRejectionIsNotRetriedAndStaysWithItsAccount() async throws {
        let keychain = FakeKeychain()
        let store = makeStore(keychain)
        try store.save(Credential(username: "a", passwordHash: "1"), for: accountA)
        try store.save(Credential(username: "b", passwordHash: "2"), for: accountB)
        let transports = [accountA: FakeTransport.answering(xml("FALSE")), accountB: .answering(xml("TRUE"))]
        let service = AuthService(store: store, makeTransport: { transports[$0]! })

        await assertThrows(.rejected) { try await service.verify(accountA) }
        await assertThrows(.rejected) { try await service.verify(accountA) }
        try await service.verify(accountB)

        XCTAssertEqual(transports[accountA]!.requests.with { $0.count }, 1)
        var state = try await service.state(of: accountA)
        XCTAssertEqual(state, .rejected)
        state = try await service.state(of: accountB)
        XCTAssertEqual(state, .verified)

        // Another process stores a new credential: the old answer no longer applies.
        try store.save(Credential(username: "a", passwordHash: "new"), for: accountA)
        state = try await service.state(of: accountA)
        XCTAssertEqual(state, .unverified)
    }

    func testOutageDoesNotMarkTheCredentialRejected() async throws {
        let keychain = FakeKeychain()
        try makeStore(keychain).save(Credential(username: "a", passwordHash: "1"), for: accountA)
        let service = makeService(keychain, .answering(Data(), status: 503))

        await assertThrows(.badStatus(503)) { try await service.verify(accountA) }
        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .unverified)
    }

    func testFailedDeletionIsReported() async throws {
        let keychain = FakeKeychain()
        let service = makeService(keychain, .answering(xml("TRUE")))
        try await service.signIn(accountA, username: "u", password: "fake")

        keychain.failure.with { $0 = errSecAuthFailed }
        await assertThrows(.keychain(errSecAuthFailed)) { try await service.signOut(accountA) }
        keychain.failure.with { $0 = nil }

        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .unverified)
    }
}

/// Holds each request until the test answers it. It does not react to task
/// cancellation, so a test decides exactly when a superseded call returns.
private final class GatedTransport: HTTPTransport {
    private typealias Reply = CheckedContinuation<(body: Data, status: Int), any Error>
    private let replies = Locked<[Reply]>([])
    let sent = Locked(0)
    let invalidated = Locked(false)
    let arrivals: AsyncStream<Void>
    let invalidations: AsyncStream<Void>
    private let arrived: AsyncStream<Void>.Continuation
    private let wasInvalidated: AsyncStream<Void>.Continuation

    init() {
        (arrivals, arrived) = AsyncStream.makeStream()
        (invalidations, wasInvalidated) = AsyncStream.makeStream()
    }

    func send(_ request: URLRequest) async throws -> (body: Data, status: Int) {
        try await withCheckedThrowingContinuation { reply in
            replies.with { $0.append(reply) }
            sent.with { $0 += 1 }
            arrived.yield()
        }
    }

    func invalidate() {
        invalidated.with { $0 = true }
        wasInvalidated.yield()
    }

    func waitForRequest() async {
        for await _ in arrivals { return }
    }

    func waitForInvalidation() async {
        for await _ in invalidations { return }
    }

    /// Answers the oldest unanswered request.
    func answer(_ loginValid: String) {
        replies.with { $0.removeFirst() }.resume(returning: (xml(loginValid), 200))
    }
}

/// Hands out transports in the order the service asks for them.
private func makeService(_ store: KeychainCredentialStore, _ transports: [GatedTransport]) -> AuthService {
    let queue = Locked(transports)
    return AuthService(store: store, makeTransport: { _ in queue.with { $0.removeFirst() } })
}

private let oldCredential = Credential(username: "u", passwordHash: "old")

final class AuthServiceRaceTests: XCTestCase {
    private func storeWithOldCredential() throws -> KeychainCredentialStore {
        let store = makeStore(FakeKeychain())
        try store.save(oldCredential, for: accountA)
        return store
    }

    func testStaleVerificationCannotOverwriteANewerSignIn() async throws {
        for staleAnswer in ["FALSE", "TRUE"] {
            let store = try storeWithOldCredential()
            let (old, new) = (GatedTransport(), GatedTransport())
            let service = makeService(store, [old, new])

            let verify = Task { try await service.verify(accountA) }
            await old.waitForRequest()
            let signIn = Task { try await service.signIn(accountA, username: "u", password: "new") }
            await new.waitForRequest()
            new.answer("TRUE")
            try await signIn.value
            old.answer(staleAnswer)

            await assertThrows(.superseded) { try await verify.value }
            let state = try await service.state(of: accountA)
            XCTAssertEqual(state, .verified)
            XCTAssertEqual(try store.credential(for: accountA), try Credential(username: "u", password: "new"))
            XCTAssertFalse(new.invalidated.with { $0 })
        }
    }

    func testFailedSignInDoesNotDiscardARejection() async throws {
        let store = try storeWithOldCredential()
        let (old, attempt) = (GatedTransport(), GatedTransport())
        let service = makeService(store, [old, attempt])

        let verify = Task { try await service.verify(accountA) }
        await old.waitForRequest()
        let signIn = Task { try await service.signIn(accountA, username: "u", password: "typo") }
        await attempt.waitForRequest()
        attempt.answer("FALSE")
        await assertThrows(.rejected) { try await signIn.value }
        old.answer("FALSE")

        await assertThrows(.rejected) { try await verify.value }
        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .rejected)
    }

    func testOverlappingVerificationsShareOneRequestAndKeepTheRejection() async throws {
        let transport = GatedTransport()
        let service = makeService(try storeWithOldCredential(), [transport])

        let first = Task { try await service.verify(accountA) }
        await transport.waitForRequest()
        let second = Task { try await service.verify(accountA) }
        while await service.verifyWaiters[accountA, default: 0] < 2 { await Task.yield() }
        transport.answer("FALSE")

        await assertThrows(.rejected) { try await first.value }
        await assertThrows(.rejected) { try await second.value }
        await assertThrows(.rejected) { try await service.verify(accountA) }
        XCTAssertEqual(transport.sent.with { $0 }, 1)
        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .rejected)
    }

    func testCredentialChangedElsewhereMakesVerificationStale() async throws {
        let store = try storeWithOldCredential()
        let transport = GatedTransport()
        let service = makeService(store, [transport])

        let verify = Task { try await service.verify(accountA) }
        await transport.waitForRequest()
        try store.save(Credential(username: "u", passwordHash: "other"), for: accountA)
        transport.answer("FALSE")

        await assertThrows(.superseded) { try await verify.value }
        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .unverified)
    }

    func testSignOutCancelsAndAwaitsInFlightSignInAndVerification() async throws {
        let store = try storeWithOldCredential()
        let (check, attempt) = (GatedTransport(), GatedTransport())
        let service = makeService(store, [check, attempt])

        let verify = Task { try await service.verify(accountA) }
        await check.waitForRequest()
        let signIn = Task { try await service.signIn(accountA, username: "u", password: "new") }
        await attempt.waitForRequest()

        let signedOut = Locked(false)
        let signOut = Task {
            try await service.signOut(accountA)
            signedOut.with { $0 = true }
        }
        await attempt.waitForInvalidation()
        await check.waitForInvalidation()
        // Runs only once signOut suspends, which is after it has deleted.
        let during = try await service.state(of: accountA)
        XCTAssertEqual(during, .signedOut)
        XCTAssertFalse(signedOut.with { $0 }, "returned while requests were still in flight")

        attempt.answer("TRUE")
        await assertThrows(.superseded) { try await signIn.value }
        XCTAssertFalse(signedOut.with { $0 }, "returned while a verification was still in flight")
        check.answer("TRUE")
        await assertThrows(.superseded) { try await verify.value }
        try await signOut.value

        XCTAssertNil(try store.credential(for: accountA))
        let state = try await service.state(of: accountA)
        XCTAssertEqual(state, .signedOut)
    }

    func testSignOutAlsoAwaitsASignInThatWasAlreadyReplaced() async throws {
        let store = makeStore(FakeKeychain())
        let (first, second) = (GatedTransport(), GatedTransport())
        let service = makeService(store, [first, second])

        let earlier = Task { try await service.signIn(accountA, username: "u", password: "1") }
        await first.waitForRequest()
        let later = Task { try await service.signIn(accountA, username: "u", password: "2") }
        await second.waitForRequest()
        await first.waitForInvalidation()

        let signedOut = Locked(false)
        let signOut = Task {
            try await service.signOut(accountA)
            signedOut.with { $0 = true }
        }
        await second.waitForInvalidation()
        second.answer("TRUE")
        await assertThrows(.superseded) { try await later.value }
        XCTAssertFalse(signedOut.with { $0 })
        first.answer("TRUE")
        await assertThrows(.superseded) { try await earlier.value }
        try await signOut.value

        XCTAssertNil(try store.credential(for: accountA))
    }

    func testCancellingSignInStoresNothing() async throws {
        let store = makeStore(FakeKeychain())
        let transport = GatedTransport()
        let service = makeService(store, [transport])

        let signIn = Task { try await service.signIn(accountA, username: "u", password: "1") }
        await transport.waitForRequest()
        signIn.cancel()
        transport.answer("TRUE")

        do {
            try await signIn.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(try store.credential(for: accountA))
    }
}

/// Answers inside URLSession, so the real transport runs without a network.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    static let seenHosts = Locked<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.seenHosts.with { $0.append(url.host!) }
        let target = URL(string: "https://elsewhere.invalid/")!
        let response = HTTPURLResponse(
            url: url, statusCode: 302, httpVersion: "HTTP/1.1",
            headerFields: ["Location": target.absoluteString]
        )!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class URLSessionTransportTests: XCTestCase {
    func testRedirectsAreNotFollowed() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let transport = URLSessionTransport(configuration: configuration)
        defer { transport.invalidate() }

        let (_, status) = try await transport.send(URLRequest(url: URL(string: "https://origin.invalid/")!))

        XCTAssertEqual(status, 302)
        XCTAssertEqual(StubProtocol.seenHosts.with { $0 }, ["origin.invalid"])
    }
}
