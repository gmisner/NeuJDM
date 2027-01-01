import CryptoKit
import Foundation
import NeuJDMCore
@testable import NeuJDMDownload

let payload = Data("synthetic test bytes, not navigation data".utf8)

func makeRequest(
    account: AccountNamespace = AccountNamespace(accountID: UUID()),
    serviceKey: String = "service",
    revision: String = "1",
    fileName: String = "payload.bin",
    size: Int? = nil,
    sha256: String? = nil
) -> DownloadRequest {
    DownloadRequest(
        account: account, serviceKey: serviceKey, revision: revision, fileName: fileName,
        expectedSize: Int64(size ?? payload.count),
        expectedSHA256: sha256 ?? SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    )
}

/// Each call plays the next step; the last one repeats.
actor FakeTransport: DownloadTransport {
    enum Step: Sendable {
        case send(Data)
        case fail(any Error, after: Data = Data())
        /// Writes the bytes, waits for `release()`, then writes the rest of the payload.
        case pause(after: Data)
    }

    private let steps: [Step]
    private(set) var calls = 0
    private(set) var cancellations = 0
    private var released = false
    private(set) var sink: DownloadSink?

    init(_ steps: Step...) {
        self.steps = steps
    }

    func release() {
        released = true
    }

    func fetch(_ request: DownloadRequest, into sink: DownloadSink) async throws {
        self.sink = sink
        let step = steps[min(calls, steps.count - 1)]
        calls += 1
        switch step {
        case .send(let data):
            try sink.write(data)
        case .fail(let error, let partial):
            try sink.write(partial)
            throw error
        case .pause(let first):
            try sink.write(first)
            do {
                while !released { try await Task.sleep(for: .milliseconds(5)) }
            } catch {
                cancellations += 1
                throw error
            }
            try sink.write(payload.dropFirst(first.count))
        }
    }
}

/// Allows until the scripted decisions say otherwise; the last one repeats.
actor FakeAuthorizer: DownloadAuthorizer {
    private var decisions: [AuthorizationDecision]
    private(set) var calls = 0

    init(_ decisions: AuthorizationDecision...) {
        self.decisions = decisions.isEmpty ? [.allow] : decisions
    }

    func set(_ decision: AuthorizationDecision) {
        decisions = [decision]
    }

    func decision(for request: DownloadRequest) async -> AuthorizationDecision {
        calls += 1
        return decisions.count > 1 ? decisions.removeFirst() : decisions[0]
    }
}
