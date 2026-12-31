import Foundation

/// Discovery failures. No case carries response content.
public enum DiscoveryError: Error, Equatable, Sendable {
    case unreadableResponse
    /// The provider did not answer `response_code` `0x0`.
    case providerError
}

/// The services listed by one account's `getserviceslist.php` response.
///
/// This only parses. Nothing here contacts the provider or writes to disk.
public struct SubscriptionCatalog: Equatable, Sendable {
    public let account: AccountNamespace
    /// In the order their first member appears in the response.
    public let offerings: [ServiceOffering]

    /// - Parameter known: the identities a person has already reviewed, with what
    ///   they were at the time. With the default, everything needs review.
    public init(
        response: Data,
        account: AccountNamespace,
        known: [ServiceIdentity: ServiceClassification] = [:]
    ) throws(DiscoveryError) {
        let entries = try ServiceListParser.services(in: response)
            // Category 2 updates the official JDM program; it is not a subscription.
            .filter { !($0.values["category"] == "2" && $0.problems.isEmpty) }
            .map { Entry($0, account: account, known: known) }

        var byIdentity: [ServiceIdentity: [Int]] = [:]
        var identitiesByID: [String: Set<ServiceIdentity>] = [:]
        for (index, entry) in entries.enumerated() {
            guard let identity = entry.subscription.identity else { continue }
            byIdentity[identity, default: []].append(index)
            identitiesByID[identity.uniqueServiceID, default: []].insert(identity)
        }

        var reasons = entries.map(\.reasons)
        for indices in byIdentity.values where indices.count > 1 {
            let members = indices.map { entries[$0].subscription }
            if Set(members.map(\.version)).count < members.count
                || Set(members.map(\.classification)).count > 1 {
                for index in indices { reasons[index].insert(.duplicateIdentity) }
            }
        }
        for (index, entry) in entries.enumerated() {
            if let id = entry.subscription.identity?.uniqueServiceID, identitiesByID[id, default: []].count > 1 {
                reasons[index].insert(.sharedServiceID)
            }
        }

        var groups: [[Int]] = []
        var bundles: [[String]: Int] = [:]
        for (index, entry) in entries.enumerated() {
            let subscription = entry.subscription
            let serial = entry.serialNumber
            // Without a serial number and version there is no safe way to group.
            guard subscription.classification.category == "8", !serial.isEmpty, !subscription.version.isEmpty
            else {
                groups.append([index])
                continue
            }
            let key = [serial, subscription.version]
            if let group = bundles[key] {
                groups[group].append(index)
            } else {
                bundles[key] = groups.count
                groups.append([index])
            }
        }

        self.account = account
        self.offerings = groups.map { group in
            let members = group.map { entries[$0].subscription }
            var all = group.reduce(into: Set<ReviewReason>()) { $0.formUnion(reasons[$1]) }
            if Set(members.map(\.classification.serviceType)).count > 1 {
                all.insert(.mixedBundle)
            }
            if Set(members.map { [$0.startDate, $0.endDate] }).count > 1 {
                all.insert(.bundleDatesDisagree)
            }
            return ServiceOffering(members: members, reviewReasons: all)
        }
    }
}

private struct Entry {
    let subscription: Subscription
    let serialNumber: String
    let reasons: Set<ReviewReason>

    init(
        _ element: ServiceListParser.Element,
        account: AccountNamespace,
        known: [ServiceIdentity: ServiceClassification]
    ) {
        var reasons = element.problems

        func value(_ name: String) -> String { element.values[name] ?? "" }
        func required(_ name: String) -> String {
            if value(name).isEmpty { reasons.insert(.missingField(name)) }
            return value(name)
        }
        func date(_ name: String, isRequired: Bool = false) -> ProviderDate? {
            let text = isRequired ? required(name) : value(name)
            guard !text.isEmpty else { return nil }
            let date = ProviderDate(text)
            if date == nil { reasons.insert(.invalidField(name)) }
            return date
        }

        let category = required("category")
        if !category.isEmpty, !["1", "8", "10"].contains(category) {
            reasons.insert(.unknownCategory)
        }
        serialNumber = category == "8" ? required("serial_number") : value("serial_number")

        let classification = ServiceClassification(
            category: category,
            serviceType: required("service_type"),
            avionics: required("avionics"),
            coverage: required("coverage_desc")
        )

        let id = required("unique_service_id")
        let code = required("service_code")
        // A field that is repeated or has markup inside has no single value to trust.
        let identityFields = ["unique_service_id", "service_code", "serial_number"]
        let trustworthy = identityFields.allSatisfy {
            !element.problems.contains(.repeatedField($0)) && !element.problems.contains(.invalidField($0))
        }
        let identity = !id.isEmpty && !code.isEmpty && trustworthy
            ? ServiceIdentity(account: account, uniqueServiceID: id, serviceCode: code, serialNumber: serialNumber)
            : nil

        if let identity, let reviewed = known[identity] {
            if reviewed != classification { reasons.insert(.classificationChanged) }
        } else {
            reasons.insert(.unrecognizedService)
        }

        let start = date("version_start_date", isRequired: true)
        let end = date("version_end_date", isRequired: true)
        if let start, let end, end < start { reasons.insert(.invalidField("version_end_date")) }

        subscription = Subscription(
            identity: identity,
            classification: classification,
            version: required("version"),
            displayVersion: value("display_version"),
            aircraftManufacturer: value("oracle_aircraft_manufacturer"),
            aircraftModel: value("oracle_aircraft_model"),
            tailNumber: value("oracle_aircraft_tail_number"),
            startDate: start,
            endDate: end,
            nextStartDate: date("next_version_start_date"),
            nextAvailableDate: date("next_version_avail_date")
        )
        self.reasons = reasons
    }
}
