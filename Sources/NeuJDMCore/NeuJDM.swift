import Foundation

/// Shared entry points for the native NeuJDM targets.
public enum NeuJDM {
    public static let version = "0.1.0-dev"
    public static let minimumMacOSVersion = "14.0"
}

/// Stable account namespace used to isolate credentials, metadata, downloads and history.
public struct AccountNamespace: Hashable, Sendable, Codable {
    public let accountID: UUID

    public init(accountID: UUID) {
        self.accountID = accountID
    }

    public init?(accountID: String) {
        guard let uuid = UUID(uuidString: accountID) else {
            return nil
        }
        self.accountID = uuid
    }

    public var directoryName: String {
        accountID.uuidString.lowercased()
    }
}
