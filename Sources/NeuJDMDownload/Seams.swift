import Foundation
import NeuJDMCore

/// What to download and how to prove it arrived intact.
///
/// `serviceKey` and `revision` are opaque to the engine. The caller derives them from
/// discovery, and no credential belongs in either: requests may be logged.
public struct DownloadRequest: Hashable, Sendable {
    public let account: AccountNamespace
    public let serviceKey: String
    public let revision: String
    public let fileName: String
    public let expectedSize: Int64
    /// 64 hex characters, either case.
    public let expectedSHA256: String

    public init(
        account: AccountNamespace,
        serviceKey: String,
        revision: String,
        fileName: String,
        expectedSize: Int64,
        expectedSHA256: String
    ) {
        self.account = account
        self.serviceKey = serviceKey
        self.revision = revision
        self.fileName = fileName
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256.lowercased()
    }
}

/// Entitlement and account policy, combined. Only `allow` permits anything.
public enum AuthorizationDecision: Equatable, Sendable {
    case allow
    case deny
    /// The caller cannot tell, for example an unreviewed service. Treated as a denial.
    case unknown
}

/// There is deliberately no default implementation. The engine asks again before
/// each attempt, before publishing and before handing out a cached file.
public protocol DownloadAuthorizer: Sendable {
    func decision(for request: DownloadRequest) async -> AuthorizationDecision
}

/// The only way bytes enter the engine.
public protocol DownloadTransport: Sendable {
    /// Writes the whole payload to `sink` in order, starting from byte zero on every call.
    /// Returning normally only means the source ended; the engine verifies the result.
    /// Implementations must honor task cancellation, and must let errors from `sink` propagate.
    func fetch(_ request: DownloadRequest, into sink: DownloadSink) async throws
}

/// Throw `transient` to allow another attempt. Every other error ends the download.
public enum DownloadTransportError: Error, Equatable, Sendable {
    case transient
    case permanent
}

public enum DownloadError: Error, Equatable, Sendable {
    case notAuthorized(AuthorizationDecision)
    case invalidRequest
    case sizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch
    /// The underlying error is dropped because it may quote a request URL.
    case transportFailed
    case storageUnavailable
}

public struct RetryPolicy: Sendable {
    public static let attemptLimit = 10

    public let maxAttempts: Int
    public let initialDelay: Duration

    /// `maxAttempts` counts the first try and is clamped to `1...attemptLimit`.
    /// The delay doubles after each failed attempt.
    public init(maxAttempts: Int = 3, initialDelay: Duration = .seconds(1)) {
        self.maxAttempts = min(max(maxAttempts, 1), Self.attemptLimit)
        self.initialDelay = initialDelay
    }
}
