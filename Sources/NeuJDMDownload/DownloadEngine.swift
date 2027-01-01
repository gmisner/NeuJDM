import Foundation

/// Staged, verified, deduplicated downloads. Identical requests share one transfer.
///
/// A returned URL was verified when it was returned. Anything that later copies it,
/// media transfer in particular, must check policy and integrity again.
public actor DownloadEngine {
    private let store: DownloadStore
    private let transport: any DownloadTransport
    private let authorizer: any DownloadAuthorizer
    private let retry: RetryPolicy
    private var flights: [DownloadRequest: Flight] = [:]

    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<URL, any Error>]
    }

    public init(
        root: URL,
        transport: any DownloadTransport,
        authorizer: any DownloadAuthorizer,
        retry: RetryPolicy = RetryPolicy()
    ) {
        store = DownloadStore(root: root)
        self.transport = transport
        self.authorizer = authorizer
        self.retry = retry
    }

    /// Returns the published file. Cancelling a caller releases only that caller; the
    /// transfer is cancelled once nobody is waiting for it.
    public func download(_ request: DownloadRequest) async throws -> URL {
        let paths = try store.paths(for: request)
        try await authorize(request)
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                join(request, paths, waiter, continuation)
            }
        } onCancel: {
            Task { await self.cancel(waiter, of: request) }
        }
    }

    /// The published file if it is present, intact and still allowed.
    public func readyFile(for request: DownloadRequest) async throws -> URL? {
        let paths = try store.paths(for: request)
        try await authorize(request)
        return try await verifiedReadyFile(paths, request)
    }

    private func join(
        _ request: DownloadRequest,
        _ paths: DownloadStore.Paths,
        _ waiter: UUID,
        _ continuation: CheckedContinuation<URL, any Error>
    ) {
        // A cancellation that arrived before this point found no waiter to remove.
        guard !Task.isCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        if flights[request] != nil {
            flights[request]?.waiters[waiter] = continuation
            return
        }
        let id = UUID()
        let task = Task {
            let result: Result<URL, any Error>
            do {
                result = .success(try await self.transfer(request, paths))
            } catch {
                result = .failure(error)
            }
            self.finish(request, id, result)
        }
        flights[request] = Flight(id: id, task: task, waiters: [waiter: continuation])
    }

    private func finish(_ request: DownloadRequest, _ id: UUID, _ result: Result<URL, any Error>) {
        // An abandoned flight may already have been replaced by a new one.
        guard let flight = flights[request], flight.id == id else { return }
        flights[request] = nil
        for continuation in flight.waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancel(_ waiter: UUID, of request: DownloadRequest) {
        guard let continuation = flights[request]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if let flight = flights[request], flight.waiters.isEmpty {
            flight.task.cancel()
            flights[request] = nil
        }
    }

    private nonisolated func authorize(_ request: DownloadRequest) async throws {
        let decision = await authorizer.decision(for: request)
        guard decision == .allow else { throw DownloadError.notAuthorized(decision) }
    }

    private nonisolated func verifiedReadyFile(
        _ paths: DownloadStore.Paths, _ request: DownloadRequest
    ) async throws -> URL? {
        try store.readyFile(paths, matching: request)
    }

    private nonisolated func transfer(
        _ request: DownloadRequest, _ paths: DownloadStore.Paths
    ) async throws -> URL {
        let lock = try await store.acquireLock(paths)
        defer { lock.release() }
        // Another engine or process may have published while this one waited.
        if let ready = try await verifiedReadyFile(paths, request) {
            try await authorize(request)
            return ready
        }

        var delay = retry.initialDelay
        var attempt = 1
        while true {
            do {
                return try await self.attempt(request, paths)
            } catch let error where attempt < retry.maxAttempts && Self.isRetryable(error) {
                try await Task.sleep(for: delay)
                delay *= 2
                attempt += 1
            }
        }
    }

    private nonisolated func attempt(
        _ request: DownloadRequest, _ paths: DownloadStore.Paths
    ) async throws -> URL {
        try Task.checkCancellation()
        try await authorize(request)
        let sink = try store.openStaging(paths, expectedSize: request.expectedSize)
        // After a successful publish there is nothing left to discard.
        defer { store.discardStaging(paths) }

        do {
            try await transport.fetch(request, into: sink)
        } catch {
            try Task.checkCancellation()
            try sink.seal()
            switch error {
            case is CancellationError, is DownloadTransportError, is DownloadError:
                throw error
            default:
                throw DownloadError.transportFailed
            }
        }
        try sink.seal()
        try store.verify(paths.staging, matches: request)
        // Policy may have changed, or everyone may have given up, during the transfer.
        try await authorize(request)
        try Task.checkCancellation()
        try store.publish(paths)
        return paths.ready
    }

    private static func isRetryable(_ error: any Error) -> Bool {
        switch error {
        case DownloadTransportError.transient, DownloadError.sizeMismatch, DownloadError.checksumMismatch:
            true
        default:
            false
        }
    }
}
