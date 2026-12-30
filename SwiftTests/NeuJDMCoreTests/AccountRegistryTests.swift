import Foundation
import XCTest
@testable import NeuJDMCore

final class AccountRegistryTests: XCTestCase {
    func testRegistryPersistsIndependentAccountsAndState() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        XCTAssertTrue(try registry.accounts().isEmpty)

        let first = try registry.register(displayName: "Flight department").namespace
        let second = try registry.register(displayName: "Flight department").namespace
        XCTAssertNotEqual(first, second)
        try registry.updateState([String].self, for: .discoveryCache, in: first) { _ in ["first"] }
        try registry.updateState([String].self, for: .discoveryCache, in: second) { _ in ["second"] }
        try registry.updateState(String.self, for: .servicePolicies, in: first) { _ in "manual" }

        let reopened = AccountRegistry(root: root)
        XCTAssertEqual(Set(try reopened.accounts().map(\.namespace)), [first, second])
        try reopened.updateAccount(in: first) {
            $0.displayName = "Renamed"
            $0.isEnabled = false
        }
        XCTAssertEqual(try registry.account(in: first)?.settings.displayName, "Renamed")
        XCTAssertEqual(try registry.account(in: first)?.settings.isEnabled, false)
        XCTAssertThrowsError(try registry.state([String].self, for: .discoveryCache, in: first)) {
            XCTAssertEqual($0 as? AccountStorageError, .disabled)
        }
        XCTAssertEqual(try registry.state([String].self, for: .discoveryCache, in: second), ["second"])
        XCTAssertNil(try registry.state(String.self, for: .servicePolicies, in: second))

        try registry.updateAccount(in: first) { $0.isEnabled = true }
        XCTAssertEqual(try reopened.state([String].self, for: .discoveryCache, in: first), ["first"])
        XCTAssertEqual(try reopened.state(String.self, for: .servicePolicies, in: first), "manual")
    }

    func testUnregisteredNamespaceAndEmptyDisplayName() throws {
        let registry = AccountRegistry(root: try temporaryRoot())
        let namespace = AccountNamespace(accountID: UUID())
        XCTAssertNil(try registry.account(in: namespace))
        XCTAssertThrowsError(try registry.updateState(Int.self, for: .discoveryCache, in: namespace) { _ in 1 }) {
            XCTAssertEqual($0 as? AccountStorageError, .notRegistered)
        }
        XCTAssertThrowsError(try registry.register(displayName: " \n")) {
            XCTAssertEqual($0 as? AccountStorageError, .emptyDisplayName)
        }
        XCTAssertTrue(try registry.accounts().isEmpty)
    }

    func testCorruptAccountIsReportedIndependentlyAndCanBeRestored() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let first = try registry.register(displayName: "First")
        let second = try registry.register(displayName: "Second")
        let record = accountFile(root, first.namespace, "account.json")
        let backup = try Data(contentsOf: record)
        let corrupt = Data("{".utf8)
        try corrupt.write(to: record, options: .atomic)

        let results = try registry.accounts()
        XCTAssertEqual(results.first { $0.namespace == first.namespace }?.result,
                       .failure(.invalidDocument(resource: "account.json")))
        XCTAssertEqual(results.first { $0.namespace == second.namespace }?.result, .success(second))
        XCTAssertThrowsError(try registry.updateAccount(in: first.namespace) { $0.displayName = "Repair" }) {
            XCTAssertEqual($0 as? AccountStorageError, .invalidDocument(resource: "account.json"))
        }
        XCTAssertEqual(try Data(contentsOf: record), corrupt)

        try backup.write(to: record, options: .atomic)
        XCTAssertEqual(try registry.account(in: first.namespace), first)
    }

    func testWrongNamespaceCacheCanBeClearedWithoutDeletingPolicy() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let first = try registry.register(displayName: "First").namespace
        let second = try registry.register(displayName: "Second").namespace
        try registry.updateState(Int.self, for: .discoveryCache, in: first) { _ in 10 }
        try registry.updateState(String.self, for: .servicePolicies, in: second) { _ in "excluded" }

        let filename = "discovery-cache.json"
        let copiedCache = try Data(contentsOf: accountFile(root, first, filename))
        let damagedCache = accountFile(root, second, filename)
        try copiedCache.write(to: damagedCache, options: .atomic)
        XCTAssertThrowsError(try registry.updateState(Int.self, for: .discoveryCache, in: second) { _ in
            XCTFail("Updates must not replace unreadable state")
            return 20
        }) {
            XCTAssertEqual($0 as? AccountStorageError, .invalidDocument(resource: filename))
        }
        XCTAssertEqual(try Data(contentsOf: damagedCache), copiedCache)

        try registry.clearDiscoveryCache(in: second)
        try registry.clearDiscoveryCache(in: second)
        XCTAssertNil(try registry.state(Int.self, for: .discoveryCache, in: second))
        XCTAssertEqual(try registry.updateState(Int.self, for: .discoveryCache, in: second) { $0 ?? 20 }, 20)
        XCTAssertEqual(try registry.state(Int.self, for: .discoveryCache, in: first), 10)
        XCTAssertEqual(try registry.state(String.self, for: .servicePolicies, in: second), "excluded")
    }

    func testMissingPublishedRecordIsReportedAndStagingIsIgnored() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let damaged = try registry.register(displayName: "Damaged")
        let healthy = try registry.register(displayName: "Healthy")
        try FileManager.default.removeItem(at: accountFile(root, damaged.namespace, "account.json"))
        let staged = root.appendingPathComponent("accounts/.register-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)

        let listings = try registry.accounts()
        XCTAssertEqual(listings.count, 2)
        XCTAssertEqual(listings.first { $0.namespace == damaged.namespace }?.result,
                       .failure(.invalidDocument(resource: "account.json")))
        XCTAssertEqual(listings.first { $0.namespace == healthy.namespace }?.result, .success(healthy))
        XCTAssertThrowsError(try registry.account(in: damaged.namespace)) {
            XCTAssertEqual($0 as? AccountStorageError, .invalidDocument(resource: "account.json"))
        }
    }

    func testFuturePolicyVersionIsPreservedAndDiscoveryStillWorks() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let namespace = try registry.register(displayName: "Example").namespace
        let filename = "service-policies.json"
        let policy = accountFile(root, namespace, filename)
        let document = Data("""
            {
                "header": {
                    "namespace": {"accountID": "\(namespace.accountID)"},
                    "filename": "\(filename)",
                    "version": 2
                },
                "value": false
            }
            """.utf8)
        try document.write(to: policy, options: .atomic)

        XCTAssertThrowsError(try registry.updateState(String.self, for: .servicePolicies, in: namespace) { _ in
            XCTFail("Future versions must be preserved")
            return "manual"
        }) {
            XCTAssertEqual($0 as? AccountStorageError, .unsupportedVersion(resource: filename, version: 2))
        }
        XCTAssertEqual(try Data(contentsOf: policy), document)
        XCTAssertEqual(try registry.updateState(Int.self, for: .discoveryCache, in: namespace) { _ in 1 }, 1)
    }

    func testDiscoveryDocumentCannotBeReadAsPolicy() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let namespace = try registry.register(displayName: "Example").namespace
        try registry.updateState(Int.self, for: .discoveryCache, in: namespace) { _ in 10 }
        let filename = "service-policies.json"
        try FileManager.default.copyItem(
            at: accountFile(root, namespace, "discovery-cache.json"),
            to: accountFile(root, namespace, filename)
        )
        XCTAssertThrowsError(try registry.state(Int.self, for: .servicePolicies, in: namespace)) {
            XCTAssertEqual($0 as? AccountStorageError, .invalidDocument(resource: filename))
        }
    }

    func testConcurrentUpdatesPreserveEveryMutation() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let namespace = try registry.register(displayName: "Example").namespace
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            let writer = AccountRegistry(root: root)
            _ = try? writer.updateState([Int].self, for: .discoveryCache, in: namespace) {
                ($0 ?? []) + [index]
            }
        }
        let values = try registry.state([Int].self, for: .discoveryCache, in: namespace)
        XCTAssertEqual(values?.sorted(), Array(0..<64))
    }

    func testOtherProcessSeesOnlyTargetAccountLockedDuringUpdate() throws {
        let root = try temporaryRoot()
        let registry = AccountRegistry(root: root)
        let first = try registry.register(displayName: "First").namespace
        let second = try registry.register(displayName: "Second").namespace
        let firstLock = accountFile(root, first, ".lock")
        let secondLock = accountFile(root, second, ".lock")
        enum EditFailure: Error { case aborted }

        try registry.updateState(Int.self, for: .discoveryCache, in: first) { _ in 7 }
        XCTAssertThrowsError(try registry.updateState(Int.self, for: .discoveryCache, in: first) { _ in
            XCTAssertEqual(try probeLockFromOtherProcess(firstLock), 2)
            XCTAssertEqual(try probeLockFromOtherProcess(secondLock), 0)
            throw EditFailure.aborted
        }) {
            XCTAssertEqual($0 as? EditFailure, .aborted)
        }
        let probeStatus = try probeLockFromOtherProcess(firstLock)
        guard probeStatus == 0 else {
            XCTFail("Expected the account lock to be released, probe status was \(probeStatus)")
            return
        }
        XCTAssertEqual(try registry.state(Int.self, for: .discoveryCache, in: first), 7)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func accountFile(_ root: URL, _ namespace: AccountNamespace, _ filename: String) -> URL {
        root.appendingPathComponent("accounts").appendingPathComponent(namespace.directoryName)
            .appendingPathComponent(filename)
    }

    private func probeLockFromOtherProcess(_ url: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", """
            use Fcntl qw(LOCK_EX LOCK_NB);
            use Errno qw(EWOULDBLOCK);
            open(my $lock, '+<', $ARGV[0]) or exit 3;
            exit 0 if flock($lock, LOCK_EX | LOCK_NB);
            exit($! == EWOULDBLOCK ? 2 : 4);
            """, url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit)
        return process.terminationStatus
    }
}
