import Foundation

/// One account's HTTP session.
///
/// The request URL carries the credential. Implementations must not log, cache
/// or persist the request.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (body: Data, status: Int)
    /// Cancels work in flight and drops session state such as cookies.
    func invalidate()
}

/// Ephemeral `URLSession`: no disk cache, cookies private to this instance, no redirects.
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public convenience init() {
        self.init(configuration: .ephemeral)
    }

    init(configuration: URLSessionConfiguration) {
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (body: Data, status: Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }

    deinit {
        session.invalidateAndCancel()
    }
}

/// A redirect could replay the credential to another host, so none are followed.
/// The 3xx response is returned to the caller and fails as a bad status.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
