// PSST (L2-D): GIF search through the psst server proxy (never directly to the provider).
//
//   GET https://app.psst.pro/gif/search?q=<query>   Authorization: Bearer <Matrix access token>
//       → the unmodified Wikimedia Commons API JSON (generator=search over animated GIF files, prop=imageinfo with
//         url, size, mime, thumburl ~220 px), every https://upload.wikimedia.org/ URL rewritten to
//         https://app.psst.pro/gif/media/
//   GET https://app.psst.pro/gif/media/<path>       same header → the GIF bytes (cached on the server)
//
// Provider: Wikimedia Commons — no API key, no user tracking, freely licensed media. The phone only ever talks to
// the psst server: any media URL outside the proxy is rewritten (upload.wikimedia.org) or dropped (anything else).
import Foundation

public struct GifItem: Identifiable, Hashable, Sendable {
    public var id: Int
    /// "File:Dancing cat.gif"
    public var title: String
    public var mediaURL: URL
    public var thumbnailURL: URL
    public var width: Int
    public var height: Int
    public var size: Int
    public var mimeType: String
    public var thumbnailWidth: Int?
    public var thumbnailHeight: Int?
    /// Plain text author (HTML stripped) and license short name from Commons `extmetadata`, if present.
    public var artist: String?
    public var license: String?

    public init(id: Int, title: String, mediaURL: URL, thumbnailURL: URL, width: Int, height: Int, size: Int,
                mimeType: String = "image/gif", thumbnailWidth: Int? = nil, thumbnailHeight: Int? = nil,
                artist: String? = nil, license: String? = nil) {
        self.id = id
        self.title = title
        self.mediaURL = mediaURL
        self.thumbnailURL = thumbnailURL
        self.width = width
        self.height = height
        self.size = size
        self.mimeType = mimeType
        self.thumbnailWidth = thumbnailWidth
        self.thumbnailHeight = thumbnailHeight
        self.artist = artist
        self.license = license
    }

    /// The file name used as the readable `body` of the sent `m.image` ("Dancing cat.gif").
    public var fileName: String {
        var name = title.hasPrefix("File:") ? String(title.dropFirst(5)) : title
        name = name.replacingOccurrences(of: "/", with: "_")
        if !name.lowercased().hasSuffix(".gif") { name += ".gif" }
        return name
    }

    /// "Wikimedia Commons · CC BY-SA 4.0 · Author"
    public var attribution: String {
        ([tr("gif_provider")] + [license, artist].compactMap { $0?.isEmpty == false ? $0 : nil }).joined(separator: " · ")
    }
}

public enum CommonsGifAPI {
    public static let proxyBase = URL(string: "https://app.psst.pro/gif/")!
    public static let providerMediaPrefix = "https://upload.wikimedia.org/"
    /// GIFs larger than this are not offered (the proxy caches them, but they are slow on mobile data).
    public static let maximumSize = 15 * 1024 * 1024

    public enum ParseError: Error {
        case invalidJSON
    }

    public static func mediaPrefix(base: URL = proxyBase) -> String {
        base.absoluteString.hasSuffix("/") ? base.absoluteString + "media/" : base.absoluteString + "/media/"
    }

    public static func searchRequest(query: String, accessToken: String, base: URL = proxyBase) -> URLRequest? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URLPath.url(base, path: "/search", query: [URLQueryItem(name: "q", value: trimmed)]) else { return nil }
        return authorized(url, accessToken: accessToken)
    }

    /// A request for GIF bytes — only for URLs on the proxy.
    public static func mediaRequest(url: URL, accessToken: String, base: URL = proxyBase) -> URLRequest? {
        guard url.absoluteString.hasPrefix(mediaPrefix(base: base)) else { return nil }
        return authorized(url, accessToken: accessToken)
    }

    /// Proxy URLs pass, provider URLs are rewritten to the proxy, everything else is refused.
    public static func proxied(_ string: String?, base: URL = proxyBase) -> URL? {
        guard let string else { return nil }
        let prefix = mediaPrefix(base: base)
        if string.hasPrefix(prefix) { return URL(string: string) }
        if string.hasPrefix(providerMediaPrefix) {
            return URL(string: prefix + string.dropFirst(providerMediaPrefix.count))
        }
        return nil
    }

    /// Parses the Commons API answer (formatversion 1 `pages` object or formatversion 2 array), in search order.
    public static func parseSearch(_ data: Data, base: URL = proxyBase) throws -> [GifItem] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ParseError.invalidJSON }
        guard let query = object["query"] as? [String: Any] else { return [] } // no results: Commons omits "query"
        let pages: [[String: Any]] = if let dictionary = query["pages"] as? [String: [String: Any]] {
            Array(dictionary.values)
        } else {
            (query["pages"] as? [[String: Any]]) ?? []
        }
        let sorted = pages.sorted { (($0["index"] as? NSNumber)?.intValue ?? .max) < (($1["index"] as? NSNumber)?.intValue ?? .max) }
        return sorted.compactMap { page in
            guard let info = (page["imageinfo"] as? [[String: Any]])?.first,
                  let id = (page["pageid"] as? NSNumber)?.intValue,
                  let title = page["title"] as? String,
                  let mime = info["mime"] as? String, mime == "image/gif",
                  let mediaURL = proxied(info["url"] as? String, base: base) else { return nil }
            let size = (info["size"] as? NSNumber)?.intValue ?? 0
            guard size <= maximumSize else { return nil }
            let metadata = info["extmetadata"] as? [String: Any]
            func meta(_ key: String) -> String? {
                ((metadata?[key] as? [String: Any])?["value"] as? String).map(plainText).flatMap { $0.isEmpty ? nil : $0 }
            }
            return GifItem(id: id,
                           title: title,
                           mediaURL: mediaURL,
                           thumbnailURL: proxied(info["thumburl"] as? String, base: base) ?? mediaURL,
                           width: (info["width"] as? NSNumber)?.intValue ?? 0,
                           height: (info["height"] as? NSNumber)?.intValue ?? 0,
                           size: size,
                           mimeType: mime,
                           thumbnailWidth: (info["thumbwidth"] as? NSNumber)?.intValue,
                           thumbnailHeight: (info["thumbheight"] as? NSNumber)?.intValue,
                           artist: meta("Artist"),
                           license: meta("LicenseShortName"))
        }
    }

    /// Strips HTML tags and decodes the common entities (Commons `Artist` is HTML).
    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, value) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func authorized(_ url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }
}

/// Where the GIF picker gets results and bytes from (the proxy in the app, mock data in the gallery and tests).
public protocol GifProviding: Sendable {
    func search(_ query: String) async throws -> [GifItem]
    func data(for url: URL) async throws -> Data
}

public enum GifProviderError: Error, Equatable {
    case noSession
    case invalidRequest
    case http(Int)
}

/// The proxy client with an in-memory cache of downloaded GIFs.
public final class CommonsGifProvider: GifProviding, @unchecked Sendable {
    private let accessToken: @Sendable () -> String?
    private let transport: HTTPTransport
    private let base: URL
    private let cache = NSCache<NSURL, NSData>()

    public init(base: URL = CommonsGifAPI.proxyBase, transport: HTTPTransport = URLSessionTransport(),
                accessToken: @escaping @Sendable () -> String?) {
        self.base = base
        self.transport = transport
        self.accessToken = accessToken
        cache.totalCostLimit = 40 * 1024 * 1024
    }

    public func search(_ query: String) async throws -> [GifItem] {
        guard let token = accessToken() else { throw GifProviderError.noSession }
        guard let request = CommonsGifAPI.searchRequest(query: query, accessToken: token, base: base) else { return [] }
        let (data, status) = try await transport.send(request)
        guard status == 200 else { throw GifProviderError.http(status) }
        return try CommonsGifAPI.parseSearch(data, base: base)
    }

    public func data(for url: URL) async throws -> Data {
        if let cached = cache.object(forKey: url as NSURL) { return cached as Data }
        guard let token = accessToken() else { throw GifProviderError.noSession }
        guard let request = CommonsGifAPI.mediaRequest(url: url, accessToken: token, base: base) else { throw GifProviderError.invalidRequest }
        let (data, status) = try await transport.send(request)
        guard status == 200 else { throw GifProviderError.http(status) }
        cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
        return data
    }
}
