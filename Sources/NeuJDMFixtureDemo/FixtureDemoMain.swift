import Foundation
import NeuJDMCore
import NeuJDMDownload

/// Fixture-only demo. It contains no network code, credentials or media access.
@main
enum FixtureDemoMain {
    private static let serviceKey = "fixture-only.synthetic-service"
    // Stands in for provider metadata, so it is pinned instead of computed from the payload.
    private static let expectedSize: Int64 = 154
    private static let expectedSHA256 = "084b254e162b295049e5d4d624867b2ebdf9731b05d9367a07fce367829ba48d"

    static func main() async throws {
        guard CommandLine.arguments.count == 1 else {
            print("Usage: NeuJDMFixtureDemo (takes no arguments)")
            exit(64)
        }
        print("""
        === NeuJDM FIXTURE DEMO ONLY ===
        Synthetic bytes from an in-process transport. No Jeppesen calls, credentials or media writes.
        The output is NOT G5000-compatible operational data. Do not copy it to avionics media.
        """)

        guard let url = Bundle.module.url(forResource: "synthetic-payload", withExtension: "txt") else {
            throw DemoFailure("The bundled synthetic payload is missing")
        }
        let payload = try Data(contentsOf: url)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("neujdm-fixture-demo-\(UUID().uuidString)", isDirectory: true)
        print("\nOutput directory: \(root.path)\n")

        let account = AccountNamespace(accountID: UUID())
        func request(_ serviceKey: String, revision: String = "fixture-1") -> DownloadRequest {
            DownloadRequest(
                account: account, serviceKey: serviceKey, revision: revision,
                fileName: "synthetic-fixture.txt",
                expectedSize: expectedSize, expectedSHA256: expectedSHA256
            )
        }

        let engine = DownloadEngine(
            root: root, transport: FixtureTransport(payload: payload), authorizer: FixtureOnlyAuthorizer(allowed: serviceKey)
        )
        let published = try await engine.download(request(serviceKey))
        guard try Data(contentsOf: published) == payload else {
            throw DemoFailure("Published bytes differ from the fixture")
        }
        print("PASS  published and verified \(payload.count) bytes (SHA-256 \(expectedSHA256))")
        print("      \(published.path)")

        do {
            _ = try await engine.download(request("unreviewed-service"))
            throw DemoFailure("An unknown service was downloaded")
        } catch DownloadError.notAuthorized(.unknown) {
            print("PASS  unknown service denied")
        }

        let truncating = DownloadEngine(
            root: root, transport: FixtureTransport(payload: payload.dropLast()),
            authorizer: FixtureOnlyAuthorizer(allowed: serviceKey),
            retry: RetryPolicy(maxAttempts: 2, initialDelay: .zero)
        )
        let partial = request(serviceKey, revision: "fixture-truncated")
        do {
            _ = try await truncating.download(partial)
            throw DemoFailure("A truncated payload was published")
        } catch DownloadError.sizeMismatch {
            guard try await truncating.readyFile(for: partial) == nil else {
                throw DemoFailure("A truncated payload became ready")
            }
            print("PASS  truncated transfer rejected after 2 attempts, nothing marked ready")
        }

        print("\nFIXTURE DEMO complete. Delete the output directory when done.")
    }
}

private struct DemoFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private struct FixtureTransport: DownloadTransport {
    let payload: Data

    func fetch(_ request: DownloadRequest, into sink: DownloadSink) async throws {
        var remaining = payload[...]
        while !remaining.isEmpty {
            try sink.write(Data(remaining.prefix(32)))
            remaining = remaining.dropFirst(32)
        }
    }
}

private struct FixtureOnlyAuthorizer: DownloadAuthorizer {
    let allowed: String

    func decision(for request: DownloadRequest) async -> AuthorizationDecision {
        request.serviceKey == allowed ? .allow : .unknown
    }
}
