import Foundation
import NeuJDMCore
import XCTest
@testable import NeuJDMDownload

final class DownloadEngineTests: XCTestCase {
    func testPublishesVerifiedBytesAndReusesThem() async throws {
        let transport = FakeTransport(.send(payload))
        let (engine, root) = try makeEngine(transport)
        let request = makeRequest()
        let missing = try await engine.readyFile(for: request)
        XCTAssertNil(missing)

        let url = try await engine.download(request)
        XCTAssertEqual(try Data(contentsOf: url), payload)
        XCTAssertEqual(url.lastPathComponent, "payload.bin")
        XCTAssertTrue(url.path.hasPrefix(root.path))
        let again = try await engine.download(request)
        XCTAssertEqual(again, url)
        let calls = await transport.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try stagingFiles(root), [])

        // A retained sink cannot touch the published file.
        let sink = await transport.sink
        XCTAssertThrowsError(try sink?.write(Data("x".utf8)))
        XCTAssertEqual(try Data(contentsOf: url), payload)
    }

    func testAccountsAndRevisionsAreSeparate() async throws {
        let transport = FakeTransport(.send(payload))
        let (engine, _) = try makeEngine(transport)
        let account = AccountNamespace(accountID: UUID())
        let first = try await engine.download(makeRequest(account: account))
        let second = try await engine.download(makeRequest())
        let third = try await engine.download(makeRequest(account: account, revision: "2"))
        XCTAssertEqual(Set([first, second, third]).count, 3)
        let calls = await transport.calls
        XCTAssertEqual(calls, 3)
    }

    func testDenyAndUnknownNeverReachTheTransport() async throws {
        for decision in [AuthorizationDecision.deny, .unknown] {
            let transport = FakeTransport(.send(payload))
            let (engine, _) = try makeEngine(transport, FakeAuthorizer(decision))
            await assertThrows(.notAuthorized(decision)) { try await engine.download(makeRequest()) }
            await assertThrows(.notAuthorized(decision)) { try await engine.readyFile(for: makeRequest()) }
            let calls = await transport.calls
            XCTAssertEqual(calls, 0)
        }
    }

    func testRevocationAppliesToCachedFiles() async throws {
        let authorizer = FakeAuthorizer()
        let (engine, _) = try makeEngine(FakeTransport(.send(payload)), authorizer)
        let request = makeRequest()
        _ = try await engine.download(request)
        await authorizer.set(.deny)
        await assertThrows(.notAuthorized(.deny)) { try await engine.download(request) }
        await assertThrows(.notAuthorized(.deny)) { try await engine.readyFile(for: request) }
    }

    func testRevocationDuringTransferBlocksPublish() async throws {
        // Allowed on entry and before the attempt, unknown by the time of publish.
        let (engine, root) = try makeEngine(
            FakeTransport(.send(payload)), FakeAuthorizer(.allow, .allow, .unknown)
        )
        await assertThrows(.notAuthorized(.unknown)) { try await engine.download(makeRequest()) }
        XCTAssertEqual(try files(root, "downloads"), [])
        XCTAssertEqual(try stagingFiles(root), [])
    }

    func testMismatchesAreNeverPublished() async throws {
        let size = Int64(payload.count)
        var corrupt = payload
        corrupt[0] ^= 1
        let cases: [(Data, DownloadError)] = [
            (payload.dropLast(), .sizeMismatch(expected: size, actual: size - 1)),
            (payload + Data([0]), .sizeMismatch(expected: size, actual: size + 1)),
            (Data(), .sizeMismatch(expected: size, actual: 0)),
            (corrupt, .checksumMismatch)
        ]
        for (data, expected) in cases {
            let transport = FakeTransport(.send(data))
            let (engine, root) = try makeEngine(transport)
            await assertThrows(expected) { try await engine.download(makeRequest()) }
            let calls = await transport.calls
            XCTAssertEqual(calls, 3, "retries are bounded")
            let ready = try await engine.readyFile(for: makeRequest())
            XCTAssertNil(ready)
            XCTAssertEqual(try files(root, "downloads"), [])
            XCTAssertEqual(try stagingFiles(root), [])
        }
    }

    func testRetryStartsOverAfterPartialTransfer() async throws {
        let transport = FakeTransport(
            .fail(DownloadTransportError.transient, after: payload.prefix(7)), .send(payload)
        )
        let (engine, _) = try makeEngine(transport)
        let url = try await engine.download(makeRequest())
        XCTAssertEqual(try Data(contentsOf: url), payload)
        let calls = await transport.calls
        XCTAssertEqual(calls, 2)
    }

    func testOnlyTransientTransportErrorsRetry() async throws {
        struct Unclassified: Error {}
        let cases: [(any Error, Int)] = [
            (DownloadTransportError.transient, 3), (DownloadTransportError.permanent, 1), (Unclassified(), 1)
        ]
        for (error, expectedCalls) in cases {
            // Even a complete payload is not ready when the transport reports failure.
            let transport = FakeTransport(.fail(error, after: payload))
            let (engine, root) = try makeEngine(transport)
            do {
                _ = try await engine.download(makeRequest())
                XCTFail("Expected a failure")
            } catch {}
            let calls = await transport.calls
            XCTAssertEqual(calls, expectedCalls)
            XCTAssertEqual(try files(root, "downloads"), [])
            XCTAssertEqual(try stagingFiles(root), [])
        }
    }

    func testConcurrentRequestsShareOneTransfer() async throws {
        let transport = FakeTransport(.pause(after: payload.prefix(5)))
        let authorizer = FakeAuthorizer()
        let (engine, _) = try makeEngine(transport, authorizer)
        let request = makeRequest()
        let tasks = (0..<20).map { _ in Task { try await engine.download(request) } }
        try await waitUntil { await authorizer.calls >= 21 }
        let partial = try await engine.readyFile(for: request)
        XCTAssertNil(partial, "staged bytes are not ready")
        await transport.release()

        var urls = Set<URL>()
        for task in tasks { urls.insert(try await task.value) }
        XCTAssertEqual(urls.count, 1)
        let calls = await transport.calls
        XCTAssertEqual(calls, 1)
    }

    func testSharedFailureReachesEveryWaiter() async throws {
        let transport = FakeTransport(.fail(DownloadTransportError.permanent))
        let (engine, _) = try makeEngine(transport)
        let request = makeRequest()
        let tasks = (0..<5).map { _ in Task { try await engine.download(request) } }
        for task in tasks {
            let result = await task.result
            XCTAssertThrowsError(try result.get())
        }
    }

    func testSeparateEnginesOnOneRootTransferOnce() async throws {
        let transport = FakeTransport(.pause(after: payload.prefix(5)))
        let (first, root) = try makeEngine(transport)
        let second = DownloadEngine(root: root, transport: transport, authorizer: FakeAuthorizer())
        let request = makeRequest()
        let a = Task { try await first.download(request) }
        try await waitUntil { await transport.calls == 1 }
        let b = Task { try await second.download(request) }
        try await Task.sleep(for: .milliseconds(100))
        await transport.release()
        let urls = try await [a.value, b.value]
        XCTAssertEqual(urls[0], urls[1])
        let calls = await transport.calls
        XCTAssertEqual(calls, 1)
    }

    func testCancellingOneWaiterKeepsTheTransfer() async throws {
        let transport = FakeTransport(.pause(after: payload.prefix(5)))
        let authorizer = FakeAuthorizer()
        let (engine, _) = try makeEngine(transport, authorizer)
        let request = makeRequest()
        let cancelled = Task { try await engine.download(request) }
        let kept = Task { try await engine.download(request) }
        try await waitUntil { await authorizer.calls >= 3 }
        cancelled.cancel()
        await assertCancelled(cancelled)
        await transport.release()
        let url = try await kept.value
        XCTAssertEqual(try Data(contentsOf: url), payload)
        let cancellations = await transport.cancellations
        XCTAssertEqual(cancellations, 0)
    }

    func testCancellingTheLastWaiterDiscardsPartialDataAndAllowsRestart() async throws {
        let transport = FakeTransport(.pause(after: payload.prefix(5)), .send(payload))
        let (engine, root) = try makeEngine(transport)
        let request = makeRequest()
        let task = Task { try await engine.download(request) }
        try await waitUntil { await transport.calls == 1 }
        task.cancel()
        await assertCancelled(task)
        try await waitUntil { await transport.cancellations == 1 }
        try await waitUntil { try self.stagingFiles(root).isEmpty }
        XCTAssertEqual(try files(root, "downloads"), [])

        let url = try await engine.download(request)
        XCTAssertEqual(try Data(contentsOf: url), payload)
    }

    func testCancellationDuringRetryDelay() async throws {
        let transport = FakeTransport(.fail(DownloadTransportError.transient))
        let (engine, _) = try makeEngine(transport, retry: RetryPolicy(initialDelay: .seconds(3600)))
        let task = Task { try await engine.download(makeRequest()) }
        try await waitUntil { await transport.calls == 1 }
        task.cancel()
        await assertCancelled(task)
    }

    func testAlreadyCancelledCallerStartsNothing() async throws {
        let transport = FakeTransport(.send(payload))
        let (engine, _) = try makeEngine(transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.download(makeRequest())
        }
        await assertCancelled(task)
        let calls = await transport.calls
        XCTAssertEqual(calls, 0)
    }

    func testLeftoverAndDamagedFilesAreNotReady() async throws {
        let transport = FakeTransport(.send(payload))
        let (engine, root) = try makeEngine(transport)
        let request = makeRequest()
        let paths = try DownloadStore(root: root).paths(for: request)

        // Simulates a crash mid-transfer.
        try FileManager.default.createDirectory(
            at: paths.staging.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try payload.write(to: paths.staging)
        let leftover = try await engine.readyFile(for: request)
        XCTAssertNil(leftover)
        let url = try await engine.download(request)
        XCTAssertEqual(try stagingFiles(root), [])

        var damaged = payload
        damaged[0] ^= 1
        for bytes in [damaged, payload.prefix(3)] {
            try bytes.write(to: url)
            let ready = try await engine.readyFile(for: request)
            XCTAssertNil(ready)
            _ = try await engine.download(request)
            XCTAssertEqual(try Data(contentsOf: url), payload)
        }

        // A symlink is not accepted, even when its target has the right bytes.
        let target = root.appendingPathComponent("elsewhere")
        try payload.write(to: target)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        let linked = try await engine.readyFile(for: request)
        XCTAssertNil(linked)
    }

    func testInvalidRequestsAreRejected() async throws {
        let transport = FakeTransport(.send(payload))
        let (engine, _) = try makeEngine(transport)
        let requests = [
            makeRequest(serviceKey: ""), makeRequest(revision: ""),
            makeRequest(fileName: ""), makeRequest(fileName: ".."),
            makeRequest(fileName: "../escape"), makeRequest(fileName: "a/b"),
            makeRequest(size: 0), makeRequest(size: -1),
            makeRequest(sha256: ""), makeRequest(sha256: String(repeating: "z", count: 64))
        ]
        for request in requests {
            await assertThrows(.invalidRequest) { try await engine.download(request) }
        }
        let calls = await transport.calls
        XCTAssertEqual(calls, 0)
    }

    func testRetryPolicyIsBounded() {
        XCTAssertEqual(RetryPolicy(maxAttempts: 0).maxAttempts, 1)
        XCTAssertEqual(RetryPolicy(maxAttempts: .max).maxAttempts, RetryPolicy.attemptLimit)
    }

    // MARK: - Helpers

    private func makeEngine(
        _ transport: FakeTransport,
        _ authorizer: FakeAuthorizer = FakeAuthorizer(),
        retry: RetryPolicy = RetryPolicy(initialDelay: .zero)
    ) throws -> (DownloadEngine, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let engine = DownloadEngine(root: root, transport: transport, authorizer: authorizer, retry: retry)
        return (engine, root)
    }

    private func files(_ root: URL, _ area: String) throws -> [String] {
        let directory = root.appendingPathComponent(area)
        guard let paths = FileManager.default.enumerator(atPath: directory.path) else { return [] }
        return paths.compactMap { $0 as? String }.filter {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path, isDirectory: &isDirectory)
            return !isDirectory.boolValue
        }
    }

    private func stagingFiles(_ root: URL) throws -> [String] {
        try files(root, "staging")
    }

    private func assertThrows<T>(
        _ expected: DownloadError, file: StaticString = #filePath, line: UInt = #line,
        _ operation: () async throws -> T
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DownloadError, expected, file: file, line: line)
        }
    }

    private func assertCancelled(_ task: Task<URL, any Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("Expected cancellation", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
        }
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
