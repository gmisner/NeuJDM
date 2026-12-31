import Foundation
import XCTest
@testable import NeuJDMCore

// Synthetic data only. No test reaches the network.

private let account = AccountNamespace(accountID: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!)
private let otherAccount = AccountNamespace(accountID: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!)

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/data/protocol/\(name)"))
}

/// A valid service; `nil` removes a field.
private func service(_ overrides: [String: String?] = [:], extra: String = "") -> String {
    var fields: [String: String?] = [
        "category": "10", "unique_service_id": "1", "service_code": "FAKE", "serial_number": "",
        "service_type": "NavData", "avionics": "Synthetic", "coverage_desc": "Testland", "version": "2601",
        "version_start_date": "2026-01-22 00:00:00", "version_end_date": "2026-02-19 00:00:00",
    ]
    fields.merge(overrides) { $1 }
    let body = fields.sorted { $0.key < $1.key }
        .compactMap { name, value in value.map { "<\(name)>\($0)</\(name)>" } }
        .joined()
    return "<service>\(body)\(extra)</service>"
}

private func chart(_ id: String, type: String = "IFR Charts", _ overrides: [String: String?] = [:]) -> String {
    let base: [String: String?] = [
        "category": "8", "unique_service_id": id, "service_code": "C\(id)",
        "serial_number": "FAKE0001", "service_type": type,
    ]
    return service(base.merging(overrides) { $1 })
}

private func response(_ services: String..., code: String = "0x0") -> Data {
    Data("<getserviceslist>\(services.joined())<response_code>\(code)</response_code></getserviceslist>".utf8)
}

private func parse(
    _ services: String...,
    known: [ServiceIdentity: ServiceClassification] = [:]
) throws -> [ServiceOffering] {
    let data = Data("<getserviceslist>\(services.joined())<response_code>0x0</response_code></getserviceslist>".utf8)
    return try SubscriptionCatalog(response: data, account: account, known: known).offerings
}

/// What a person approving everything in `offerings` would store.
private func approving(_ offerings: [ServiceOffering]) -> [ServiceIdentity: ServiceClassification] {
    offerings.flatMap(\.members).reduce(into: [:]) { known, member in
        if let identity = member.identity { known[identity] = member.classification }
    }
}

final class SubscriptionCatalogTests: XCTestCase {
    func testMixedFixture() throws {
        let data = try fixture("getserviceslist_mixed.xml")
        let catalog = try SubscriptionCatalog(response: data, account: account)

        // Two single services and one chart bundle; the category 2 entry is skipped.
        XCTAssertEqual(catalog.offerings.map(\.members.count), [1, 1, 2])
        XCTAssertEqual(catalog.offerings.map(\.reviewReasons), [
            [.unrecognizedService], [.unrecognizedService], [.unrecognizedService, .mixedBundle],
        ])

        let nav = try XCTUnwrap(catalog.offerings[0].members.first)
        XCTAssertEqual(nav.identity, ServiceIdentity(
            account: account, uniqueServiceID: "900001", serviceCode: "FAKE-NAV", serialNumber: ""
        ))
        XCTAssertEqual(nav.version, "2601")
        XCTAssertEqual(nav.startDate, ProviderDate("2026-01-22 00:00:00"))
        XCTAssertEqual(nav.endDate, ProviderDate("2026-02-19 00:00:00"))
        XCTAssertNil(nav.nextStartDate)
        XCTAssertEqual(catalog.offerings[2].members.map(\.classification.serviceType), ["IFR Charts", "VFR Charts"])

        // Approval clears single services, but a mixed bundle stays blocked.
        let again = try SubscriptionCatalog(response: data, account: account, known: approving(catalog.offerings))
        XCTAssertEqual(again.offerings.map(\.reviewReasons), [[], [], [.mixedBundle]])
        XCTAssertEqual(again.offerings.map(\.requiresReview), [false, false, true])
    }

    func testProviderAndMalformedResponsesThrow() throws {
        let cases: [(Data, DiscoveryError)] = [
            (try fixture("getserviceslist_error.xml"), .providerError),
            (Data("<getserviceslist/>".utf8), .providerError),
            (response(service(), code: "0x1"), .providerError),
            (response("<response_code>0x0</response_code>"), .providerError),
            (Data("<html><body>oops".utf8), .unreadableResponse),
            (Data(), .unreadableResponse),
            (Data("""
            <?xml version="1.0"?><!DOCTYPE r [<!ENTITY a "x">]>
            <getserviceslist><response_code>0x0</response_code></getserviceslist>
            """.utf8), .unreadableResponse),
        ]
        for (data, expected) in cases {
            XCTAssertThrowsError(try SubscriptionCatalog(response: data, account: account)) {
                XCTAssertEqual($0 as? DiscoveryError, expected)
            }
        }
    }

    func testIdentitySurvivesANewCycleButNotAnotherAccount() throws {
        let known = approving(try parse(service()))
        let next = service([
            "version": "2602", "version_start_date": "2026-02-19 00:00:00",
            "version_end_date": "2026-03-19 00:00:00",
        ])
        XCTAssertEqual(try parse(next, known: known).first?.reviewReasons, [])

        let other = try SubscriptionCatalog(response: response(service()), account: otherAccount, known: known)
        XCTAssertEqual(other.offerings.first?.reviewReasons, [.unrecognizedService])
    }

    func testAnyIdentityOrClassificationChangeNeedsReview() throws {
        let known = approving(try parse(service()))
        for field in ["unique_service_id", "service_code", "serial_number"] {
            XCTAssertEqual(
                try parse(service([field: "changed"]), known: known).first?.reviewReasons,
                [.unrecognizedService], field
            )
        }
        for field in ["service_type", "avionics", "coverage_desc"] {
            XCTAssertEqual(
                try parse(service([field: "changed"]), known: known).first?.reviewReasons,
                [.classificationChanged], field
            )
        }
        XCTAssertEqual(
            try parse(service(["category": "1"]), known: known).first?.reviewReasons,
            [.classificationChanged]
        )
    }

    func testUnknownCategoryKeepsTheRestOfTheList() throws {
        let services = [service(["category": "99"]), service(["unique_service_id": "2"])]
        let data = response(services[0], services[1])
        let first = try SubscriptionCatalog(response: data, account: account).offerings
        let offerings = try SubscriptionCatalog(response: data, account: account, known: approving(first)).offerings

        XCTAssertEqual(offerings.map(\.reviewReasons), [[.unknownCategory], []])
    }

    func testMissingAndInvalidFieldsNeedReview() throws {
        let required = [
            "category", "unique_service_id", "service_code", "service_type", "avionics",
            "coverage_desc", "version", "version_start_date", "version_end_date",
        ]
        for field in required {
            for value in [nil, "", "  "] as [String?] {
                let offering = try XCTUnwrap(parse(service([field: value])).first)
                XCTAssertTrue(offering.reviewReasons.contains(.missingField(field)), field)
            }
        }
        for field in ["unique_service_id", "service_code"] {
            XCTAssertNil(try parse(service([field: nil])).first?.members.first?.identity)
        }

        let invalid: [(String, String)] = [
            ("version_start_date", "2026-02-29 00:00:00"),
            ("version_end_date", "2026-01-01 00:00:00"),  // before the start
            ("next_version_start_date", "soon"),
            ("next_version_avail_date", "2026-01-22"),
        ]
        for (field, value) in invalid {
            let offering = try XCTUnwrap(parse(service([field: value])).first)
            XCTAssertTrue(offering.reviewReasons.contains(.invalidField(field)), field)
        }
    }

    func testRepeatedOrNestedIdentityFieldsGiveNoIdentity() throws {
        let repeated = try XCTUnwrap(parse(service(extra: "<service_code>OTHER</service_code>")).first)
        XCTAssertTrue(repeated.reviewReasons.contains(.repeatedField("service_code")))
        XCTAssertNil(repeated.members.first?.identity)

        let nested = try XCTUnwrap(parse(service(["unique_service_id": "1<x>2</x>"])).first)
        XCTAssertTrue(nested.reviewReasons.contains(.invalidField("unique_service_id")))
        XCTAssertNil(nested.members.first?.identity)
    }

    func testCategoryTwoIsSkippedOnlyWhenUnambiguous() throws {
        XCTAssertEqual(try parse("<service><category>2</category></service>"), [])
        let conflicting = try parse(service(["category": "2"], extra: "<category>10</category>"))
        XCTAssertEqual(conflicting.count, 1)
        XCTAssertTrue(conflicting[0].reviewReasons.contains(.repeatedField("category")))
    }

    func testDuplicateAndSharedIdentifiersAreAmbiguous() throws {
        let duplicates = try parse(service(), service())
        XCTAssertEqual(duplicates.map { $0.reviewReasons.contains(.duplicateIdentity) }, [true, true])

        let conflicting = try parse(service(), service(["version": "2602", "service_type": "Other"]))
        XCTAssertEqual(conflicting.map { $0.reviewReasons.contains(.duplicateIdentity) }, [true, true])

        let shared = try parse(service(), service(["service_code": "OTHER"]))
        XCTAssertEqual(shared.map { $0.reviewReasons.contains(.sharedServiceID) }, [true, true])

        // Current and next cycle of one service are not a conflict.
        let cycles = try parse(service(), service(["version": "2602"]))
        XCTAssertEqual(cycles.map(\.reviewReasons), [[.unrecognizedService], [.unrecognizedService]])
    }

    func testChartBundles() throws {
        let first = try parse(chart("1"), chart("2"))
        XCTAssertEqual(first.map(\.members.count), [2])
        XCTAssertEqual(try parse(chart("1"), chart("2"), known: approving(first)).first?.reviewReasons, [])

        // One unapproved member blocks the whole bundle.
        let added = try parse(chart("1"), chart("2"), chart("3"), known: approving(first))
        XCTAssertEqual(added.map(\.reviewReasons), [[.unrecognizedService]])

        let dates = try parse(chart("1"), chart("2", ["version_end_date": "2026-03-19 00:00:00"]))
        XCTAssertTrue(try XCTUnwrap(dates.first).reviewReasons.contains(.bundleDatesDisagree))

        // No serial number: never merged, and flagged.
        let loose = try parse(chart("1", ["serial_number": ""]), chart("2", ["serial_number": ""]))
        XCTAssertEqual(loose.count, 2)
        XCTAssertTrue(loose.allSatisfy { $0.reviewReasons.contains(.missingField("serial_number")) })
    }
}

final class ProviderDateTests: XCTestCase {
    func testStrictParsingAndOrder() throws {
        XCTAssertNotNil(ProviderDate("2028-02-29 23:59:59"))
        for text in [
            "", "2026-02-29 00:00:00", "2100-02-29 00:00:00", "2026-13-01 00:00:00", "2026-00-01 00:00:00",
            "2026-01-00 00:00:00", "2026-01-01 24:00:00", "2026-01-01 00:60:00", "2026-1-01 00:00:00",
            "2026-01-01T00:00:00", "2026-01-01 00:00:00Z", "+026-01-01 00:00:00",
        ] {
            XCTAssertNil(ProviderDate(text), text)
        }
        XCTAssertLessThan(
            try XCTUnwrap(ProviderDate("2026-01-31 23:59:59")),
            try XCTUnwrap(ProviderDate("2026-02-01 00:00:00"))
        )
    }
}
