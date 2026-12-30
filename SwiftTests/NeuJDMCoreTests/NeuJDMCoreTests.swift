import XCTest
@testable import NeuJDMCore

final class NeuJDMCoreTests: XCTestCase {
    func testVersionMetadataIsStable() {
        XCTAssertEqual(NeuJDM.version, "0.1.0-dev")
        XCTAssertEqual(NeuJDM.minimumMacOSVersion, "14.0")
    }

    func testAccountNamespaceNormalizesUUIDAndRejectsInvalidValues() {
        XCTAssertNil(AccountNamespace(accountID: "not-a-uuid"))

        let namespace = AccountNamespace(accountID: "123E4567-E89B-12D3-A456-426614174000")
        XCTAssertEqual(namespace?.directoryName, "123e4567-e89b-12d3-a456-426614174000")
    }
}
