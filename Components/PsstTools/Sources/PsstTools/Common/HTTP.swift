// PSST (L2-D): minimal HTTP transport so the MSC4140 and GIF clients are testable without the network.
import Foundation

/// A Matrix session as needed for direct client-server API calls.
public struct PsstServerSession: Sendable, Equatable {
    public var homeserverURL: URL
    public var accessToken: String

    public init(homeserverURL: URL, accessToken: String) {
        self.homeserverURL = homeserverURL
        self.accessToken = accessToken
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// A Matrix error body: {"errcode": "...", "error": "..."}.
public struct MatrixErrorBody: Sendable, Equatable, Error {
    public var status: Int
    public var errcode: String?
    public var message: String?

    public init(status: Int, data: Data) {
        self.status = status
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        errcode = object?["errcode"] as? String
        message = object?["error"] as? String
    }
}

enum URLPath {
    /// Percent-encodes one path segment (room IDs contain `!` and `:`, which are fine, but never `/`, `?`, `#`).
    static func segment(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// `base` + path (base may carry a path prefix with or without trailing slash).
    static func url(_ base: URL, path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let prefix = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = prefix + path
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.name, value: $0.value?.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed))
            }
        }
        return components.url
    }
}

extension CharacterSet {
    /// RFC 3986 unreserved ASCII only (so `&`, `=`, `+`, non-ASCII letters are always percent-encoded).
    static let urlQueryValueAllowed: CharacterSet = {
        CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    }()
}
