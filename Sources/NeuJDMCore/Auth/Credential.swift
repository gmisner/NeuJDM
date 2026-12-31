import CryptoKit
import Foundation

/// A username and password hash for the provider.
///
/// The hash works as the password (see docs/protocol/AUTH.md), so it gets the
/// same care: it is never printed, reflected, or `Codable`, and the only place
/// it is written is the Keychain.
public struct Credential: Equatable, Sendable {
    let username: String
    let passwordHash: String

    /// Hashes the password right away. The password itself is not kept.
    public init(username: String, password: String) throws(AuthError) {
        guard !username.isEmpty, !password.isEmpty else { throw .invalidInput }
        self.username = username
        self.passwordHash = Data(Insecure.MD5.hash(data: Data(password.utf8))).base64EncodedString()
    }

    init(username: String, passwordHash: String) {
        self.username = username
        self.passwordHash = passwordHash
    }
}

extension Credential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Credential(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Authentication failures. No case carries a URL, a response body or an
/// underlying `Error`, because any of those can hold the credential.
public enum AuthError: Error, Equatable, Sendable {
    case invalidInput
    case notSignedIn
    /// The provider answered and did not accept the login.
    case rejected
    case transport(URLError.Code)
    case badStatus(Int)
    case unreadableResponse
    case keychain(OSStatus)
    /// A newer sign-in or sign-out for the same account happened while this one was waiting.
    case superseded
}
