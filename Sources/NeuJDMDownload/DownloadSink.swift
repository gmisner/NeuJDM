import Foundation

/// Receives one attempt's bytes into a staging file. Closed by the engine before
/// verification, so a transport that keeps a reference cannot alter a published file.
public final class DownloadSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var failure: DownloadError?
    private let expectedSize: Int64

    init(handle: FileHandle, expectedSize: Int64) {
        self.handle = handle
        self.expectedSize = expectedSize
    }

    public func write(_ data: Data) throws {
        try Task.checkCancellation()
        try lock.withLock {
            if let failure { throw failure }
            guard let handle else { throw DownloadError.storageUnavailable }
            let total = received + Int64(data.count)
            // Stop at the first excess byte so a bad source cannot fill the disk.
            guard total <= expectedSize else {
                throw fail(.sizeMismatch(expected: expectedSize, actual: total))
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                throw fail(.storageUnavailable)
            }
            received = total
        }
    }

    /// Flushes and closes. Throws the first write failure even if the transport swallowed it.
    func seal() throws {
        try lock.withLock {
            guard let handle else { return }
            self.handle = nil
            defer { try? handle.close() }
            if let failure { throw failure }
            do {
                try handle.synchronize()
            } catch {
                throw DownloadError.storageUnavailable
            }
        }
    }

    private func fail(_ error: DownloadError) -> DownloadError {
        failure = error
        return error
    }
}
