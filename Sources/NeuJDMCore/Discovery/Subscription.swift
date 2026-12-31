import Foundation

/// What makes a service the same service from one cycle to the next.
///
/// The cycle version is left out on purpose. Whether the provider keeps the
/// other fields stable is unverified, so a change in any of them produces a new
/// identity, which is unrecognized and therefore needs review.
public struct ServiceIdentity: Hashable, Sendable, Codable {
    public let account: AccountNamespace
    public let uniqueServiceID: String
    public let serviceCode: String
    /// Empty for services that have none.
    public let serialNumber: String
}

/// What a review decision was made about. If any of this changes under the same
/// identity, the decision no longer applies.
public struct ServiceClassification: Hashable, Sendable, Codable {
    public let category: String
    public let serviceType: String
    public let avionics: String
    public let coverage: String
}

/// A date exactly as the provider wrote it (`yyyy-MM-dd HH:mm:ss`).
///
/// The provider sends no time zone and which one it means is unverified, so this
/// is deliberately not a `Date`.
public struct ProviderDate: Hashable, Comparable, Sendable, Codable {
    public let year, month, day, hour, minute, second: Int

    public init?(_ text: String) {
        let shape = "0000-00-00 00:00:00".utf8
        let bytes = text.utf8
        guard bytes.count == shape.count,
              zip(bytes, shape).allSatisfy({ byte, expected in
                  expected == UInt8(ascii: "0")
                      ? (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                      : byte == expected
              })
        else { return nil }

        let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        (year, month, day, hour, minute, second) = (parts[0], parts[1], parts[2], parts[3], parts[4], parts[5])

        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard year > 0, (1...12).contains(month), (1...lengths[month - 1]).contains(day),
              hour < 24, minute < 60, second < 60
        else { return nil }
    }

    public static func < (a: ProviderDate, b: ProviderDate) -> Bool {
        (a.year, a.month, a.day, a.hour, a.minute, a.second)
            < (b.year, b.month, b.day, b.hour, b.minute, b.second)
    }
}

/// Why an offering must not be downloaded or transferred without a person looking at it.
public enum ReviewReason: Hashable, Sendable {
    /// No stored decision exists for this identity.
    case unrecognizedService
    /// The identity is known but its category, type, avionics or coverage changed.
    case classificationChanged
    case unknownCategory
    /// The associated value is the XML element name, never its content.
    case missingField(String)
    case invalidField(String)
    case repeatedField(String)
    /// Two elements claim the same identity for one cycle, or disagree on what it is.
    case duplicateIdentity
    /// One `unique_service_id` is used for different services.
    case sharedServiceID
    /// A chart bundle holds different service types.
    case mixedBundle
    /// The members of a chart bundle have different effective dates.
    case bundleDatesDisagree
}

/// One `<service>` element. Contains private data such as tail numbers; do not log it.
public struct Subscription: Equatable, Sendable {
    /// `nil` when the response does not say enough to identify the service.
    public let identity: ServiceIdentity?
    public let classification: ServiceClassification
    public let version: String
    public let displayVersion: String
    public let aircraftManufacturer: String
    public let aircraftModel: String
    public let tailNumber: String
    public let startDate: ProviderDate?
    public let endDate: ProviderDate?
    public let nextStartDate: ProviderDate?
    public let nextAvailableDate: ProviderDate?
}

/// The unit that is reviewed and downloaded: one service, or a chart bundle
/// (category 8 services sharing a serial number and version).
public struct ServiceOffering: Equatable, Sendable {
    public let members: [Subscription]
    public let reviewReasons: Set<ReviewReason>

    /// Policy (#6) may only act automatically when this is `false`.
    public var requiresReview: Bool { !reviewReasons.isEmpty }
}
