import CryptoKit
import Foundation

/// The upstream login request and response (docs/protocol/AUTH.md).
///
/// Live use is not authorized without a separate test plan, and is limited to the
/// licensed scope (docs/protocol/AUTH.md). Nothing in the app or agent calls this.
public struct ProtocolClient: Sendable {
    static let baseURL = "https://jsum.jeppesen.com/jsum"
    static let jdamVersion = "3.16.0.2"
    static let clientType = "jdmx_win"
    static let covCheckConstant = "L15ak3y"

    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Returns when the provider accepts the credential, throws otherwise.
    public func verifyLogin(
        _ credential: Credential,
        using transport: any HTTPTransport
    ) async throws {
        let request = request(path: "verifylogin.php", credential: credential)

        let body: Data
        let status: Int
        do {
            (body, status) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            // Keep the code only; the error's userInfo holds the full URL.
            throw AuthError.transport(error.code)
        } catch {
            throw AuthError.transport(.unknown)
        }

        guard (200..<300).contains(status) else { throw AuthError.badStatus(status) }
        guard let loginValid = LoginResponseParser.loginValid(in: body) else {
            throw AuthError.unreadableResponse
        }
        guard loginValid == "TRUE" else { throw AuthError.rejected }
    }

    func request(path: String, credential: Credential) -> URLRequest {
        let date = Self.dateString(now())
        let covCheck = Insecure.MD5.hash(data: Data((date + Self.covCheckConstant).utf8))
            .map { String(format: "%02x", $0) }
            .joined()

        let parameters = [
            ("username", credential.username),
            ("pwhash", credential.passwordHash),
            ("jdam_version", Self.jdamVersion),
            ("client_type", Self.clientType),
            ("cov_check", covCheck),
        ]
        // URLComponents leaves "+" alone, which a server reads as a space, and
        // base64 hashes contain it. Encode everything outside the unreserved set.
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let query = parameters
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
            .joined(separator: "&")

        // Every part is a constant or percent-encoded, so this cannot fail.
        var request = URLRequest(url: URL(string: "\(Self.baseURL)/\(path)?\(query)")!)
        request.httpMethod = "GET"
        request.setValue(date, forHTTPHeaderField: "Date")
        return request
    }

    static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM dd HH:mm:ss yyyy"
        return formatter.string(from: date)
    }
}

/// Reads the first `login_valid` child of the root. External entities stay off (the default).
private final class LoginResponseParser: NSObject, XMLParserDelegate {
    private var depth = 0
    private var capturing = false
    private var value: String?

    static func loginValid(in data: Data) -> String? {
        let delegate = LoginResponseParser()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        return parser.parse() ? delegate.value : nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        depth += 1
        if depth == 2, elementName == "login_valid", value == nil {
            capturing = true
            value = ""
        } else {
            capturing = false
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing { value?.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        depth -= 1
        capturing = false
    }
}
