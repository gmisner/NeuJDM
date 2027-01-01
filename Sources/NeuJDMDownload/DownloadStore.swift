import CryptoKit
import Darwin
import Foundation

/// On-disk layout below the engine's root. A file exists under `downloads/` only after
/// it passed verification, and it is verified again every time it is looked up.
///
///     downloads/<account>/<key>/<fileName>   ready
///     staging/<account>/<key>.partial        never ready
///     locks/<account>-<key>.lock
struct DownloadStore: Sendable {
    let root: URL

    struct Paths: Sendable {
        let ready: URL
        let staging: URL
        let lock: URL
    }

    func paths(for request: DownloadRequest) throws -> Paths {
        let name = request.fileName
        guard !request.serviceKey.isEmpty,
              !request.revision.isEmpty,
              !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
              !name.contains("/"), !name.contains("\0"),
              request.expectedSize > 0,
              request.expectedSHA256.utf8.count == 64,
              request.expectedSHA256.allSatisfy(\.isHexDigit) else {
            throw DownloadError.invalidRequest
        }
        // Hashing keeps provider strings out of paths.
        let identity = [
            request.serviceKey, request.revision, name,
            String(request.expectedSize), request.expectedSHA256
        ]
        let key = Self.hex(SHA256.hash(data: try JSONEncoder().encode(identity)))
        let account = request.account.directoryName
        return Paths(
            ready: root.appendingPathComponent("downloads/\(account)/\(key)", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false),
            staging: root.appendingPathComponent("staging/\(account)/\(key).partial"),
            lock: root.appendingPathComponent("locks/\(account)-\(key).lock")
        )
    }

    /// Serializes writers of one key across engines and processes.
    func acquireLock(_ paths: Paths) async throws -> FileLock {
        try createParent(of: paths.lock)
        let descriptor = open(paths.lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DownloadError.storageUnavailable }
        do {
            while flock(descriptor, LOCK_EX | LOCK_NB) == -1 {
                guard errno == EWOULDBLOCK || errno == EINTR else { throw DownloadError.storageUnavailable }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            close(descriptor)
            throw error
        }
        return FileLock(descriptor: descriptor)
    }

    /// Call only while holding the key's lock. Truncates whatever an interrupted run left.
    func openStaging(_ paths: Paths, expectedSize: Int64) throws -> DownloadSink {
        try createParent(of: paths.staging)
        discardStaging(paths)
        let descriptor = open(paths.staging.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DownloadError.storageUnavailable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return DownloadSink(handle: handle, expectedSize: expectedSize)
    }

    func discardStaging(_ paths: Paths) {
        unlink(paths.staging.path)
    }

    /// Checks the bytes on disk, not the bytes the transport claimed to send.
    func verify(_ url: URL, matches request: DownloadRequest) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw DownloadError.storageUnavailable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw DownloadError.storageUnavailable
        }
        guard Int64(info.st_size) == request.expectedSize else {
            throw DownloadError.sizeMismatch(expected: request.expectedSize, actual: Int64(info.st_size))
        }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: chunk)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DownloadError.storageUnavailable
        }
        guard Self.hex(hasher.finalize()) == request.expectedSHA256 else {
            throw DownloadError.checksumMismatch
        }
    }

    /// Nil when there is nothing usable. Damaged files stay in place until replaced.
    func readyFile(_ paths: Paths, matching request: DownloadRequest) throws -> URL? {
        do {
            try verify(paths.ready, matches: request)
            return paths.ready
        } catch is DownloadError {
            return nil
        }
    }

    /// Atomic rename within one volume: readers see the old state or the whole new file.
    func publish(_ paths: Paths) throws {
        try createParent(of: paths.ready)
        guard rename(paths.staging.path, paths.ready.path) == 0 else {
            throw DownloadError.storageUnavailable
        }
        // Best effort. A rename lost to power failure only means downloading again.
        let directory = open(paths.ready.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        if directory >= 0 {
            fsync(directory)
            close(directory)
        }
    }

    private func createParent(of url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        } catch {
            throw DownloadError.storageUnavailable
        }
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

struct FileLock: Sendable {
    let descriptor: Int32

    func release() {
        close(descriptor)
    }
}
