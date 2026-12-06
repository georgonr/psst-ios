//
// PSST (D111): psst links — builder and parser.
//
// SPDX-License-Identifier: AGPL-3.0-only
//
// Generated format (docs/decisions D111, shared with Android and web/desktop):
//   user                https://psst.pro/u/@alice:psst.pro
//   room by alias       https://psst.pro/r/%23general:psst.pro
//   room by id          https://psst.pro/r/!AbCd:psst.pro?via=psst.pro
//   event in a room     https://psst.pro/r/!AbCd:psst.pro/$evtId?via=psst.pro   (or /r/%23general:psst.pro/$evtId)
//   community (R-2701)  https://psst.pro/c/!Space:psst.pro?via=psst.pro             (or /c/%23club:psst.pro?via=psst.pro)
// Each identifier is one path segment, encoded like JavaScript's encodeURIComponent except that @ ! $ : stay literal.
//
// Accepted when parsing: the generated form, the fragment form https://psst.pro/r/#general:psst.pro[/$evt], the host
// www.psst.pro, and everything accepted before psst links existed: matrix.to links, matrix: URIs (MSC2312) and
// element-style web client links (https://app.psst.pro/#/room/…, #/user/…). Converting such INPUT is fine; nothing
// here generates a matrix.to link except `PsstLinks.composerMentionHref` (see ComposerMentionHref.swift).

import Foundation

public enum PsstLinks {
    /// The base of every shareable psst link.
    public static let baseURLString = "https://psst.pro"
    /// Hosts that serve psst links (the app's Associated Domains contain `applinks:psst.pro`).
    public static let hosts: Set<String> = ["psst.pro", "www.psst.pro"]
    /// The psst web client (element-style `#/room/…` links), also the OAuth client_uri host.
    public static let defaultElementWebHosts = ["app.psst.pro"]

    // MARK: - Building

    /// The https://psst.pro link for `link`, or nil when an identifier is malformed.
    public static func permalink(for link: PsstLink) -> String? {
        guard link.isValid else { return nil }

        var path: String
        var allowsVia = false
        // PSST (R-2701): community links (`/c/`) are a room ID or an alias, always with `via` (spec R-2701 §Links).
        if link.isCommunity {
            switch link.id {
            case .room(let roomID):
                path = "/c/" + encodeSegment(roomID)
            case .roomAlias(let alias):
                path = "/c/" + encodeSegment(alias)
            default:
                return nil
            }
            let via = link.via.filter { !$0.isEmpty }
            if !via.isEmpty {
                path += "?" + via.map { "via=" + encodeSegment($0) }.joined(separator: "&")
            }
            return baseURLString + path
        }
        switch link.id {
        case .user(let userID):
            path = "/u/" + encodeSegment(userID)
        case .room(let roomID):
            path = "/r/" + encodeSegment(roomID)
            allowsVia = true
        case .roomAlias(let alias):
            path = "/r/" + encodeSegment(alias)
        case .eventOnRoomID(let roomID, let eventID):
            path = "/r/" + encodeSegment(roomID) + "/" + encodeSegment(eventID)
            allowsVia = true
        case .eventOnRoomAlias(let alias, let eventID):
            path = "/r/" + encodeSegment(alias) + "/" + encodeSegment(eventID)
        }

        let via = allowsVia ? link.via.filter { !$0.isEmpty } : []
        if !via.isEmpty {
            path += "?" + via.map { "via=" + encodeSegment($0) }.joined(separator: "&")
        }
        return baseURLString + path
    }

    public static func permalinkURL(for link: PsstLink) -> URL? {
        permalink(for: link).flatMap(URL.init(string:))
    }

    public static func userPermalink(_ userID: String) -> String? {
        permalink(for: .user(userID))
    }

    public static func roomAliasPermalink(_ alias: String) -> String? {
        permalink(for: .roomAlias(alias))
    }

    public static func roomPermalink(_ roomID: String, via: [String] = []) -> String? {
        permalink(for: .room(roomID, via: via))
    }

    public static func eventPermalink(_ eventID: String, roomID: String, via: [String] = []) -> String? {
        permalink(for: .event(eventID, inRoom: roomID, via: via))
    }

    public static func eventPermalink(_ eventID: String, roomAlias: String) -> String? {
        permalink(for: .event(eventID, inRoomAlias: roomAlias))
    }

    /// PSST (R-2701): https://psst.pro/c/<space ID or alias>?via=<server> — the invite link of a community.
    public static func communityPermalink(_ spaceIDOrAlias: String, via: [String]) -> String? {
        permalink(for: .community(spaceIDOrAlias, via: via))
    }

    /// Converts any accepted permalink (e.g. the matrix.to string the Matrix SDK returns, with the via servers it
    /// computed) into the psst.pro link. Returns nil for anything that is not a Matrix permalink.
    public static func psstPermalink(convertingPermalink string: String,
                                     elementWebHosts: [String] = defaultElementWebHosts) -> String? {
        parse(string, elementWebHosts: elementWebHosts).flatMap(permalink(for:))
    }

    /// encodeURIComponent, except that `@ ! $ :` stay literal. `#` always becomes `%23`.
    public static func encodeSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? value
    }

    // encodeURIComponent leaves A–Z a–z 0–9 - _ . ! ~ * ' ( ) unescaped; psst additionally keeps @ $ : literal.
    static let segmentAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        set.insert(charactersIn: "-_.!~*'()")
        set.insert(charactersIn: "@$:")
        return set
    }()

    // MARK: - Parsing

    /// Parses a psst.pro / www.psst.pro link only (the generated form and the fragment form).
    public static func parsePsstLink(_ string: String) -> PsstLink? {
        guard let url = RawURL(string), url.isHTTP, hosts.contains(url.host) else { return nil }
        
        let pathSegments = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let kind = pathSegments.first else { return nil }
        var via = viaServers(fromPercentEncodedQuery: url.query)
        
        var identifiers = Array(pathSegments.dropFirst()).compactMap { $0.removingPercentEncoding }
        guard identifiers.count == pathSegments.count - 1 else { return nil }
        
        // Fragment form: https://psst.pro/r/#general:psst.pro[/$evt][?via=…] — the alias without its `#`.
        if identifiers.isEmpty, let fragment = url.fragment, !fragment.isEmpty {
            let (fragmentPath, fragmentQuery) = splitQuery(fragment)
            let fragmentSegments = fragmentPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let decoded = fragmentSegments.compactMap { $0.removingPercentEncoding }
            guard decoded.count == fragmentSegments.count, var first = decoded.first else { return nil }
            if kind == "r" || kind == "c", !first.hasPrefix("#"), !first.hasPrefix("!") { // PSST (R-2701): also /c/#alias
                first = "#" + first
            } else if kind == "u", !first.hasPrefix("@") {
                first = "@" + first
            }
            identifiers = [first] + decoded.dropFirst()
            via += viaServers(fromPercentEncodedQuery: fragmentQuery)
        }
        
        let link: PsstLink?
        switch (kind, identifiers.count) {
        case ("u", 1):
            link = .init(id: .user(identifiers[0]), via: via)
        case ("r", 1), ("r", 2):
            link = roomLink(identifiers, via: via)
        case ("c", 1): // PSST (R-2701): community (space) — opens the community preview
            link = roomLink(identifiers, via: via).map { PsstLink(id: $0.id, via: via, isCommunity: true) }
        default:
            link = nil
        }
        return link.flatMap { $0.isValid ? $0 : nil }
    }
    
    /// Parses every link form psst opens: psst.pro (incl. fragment form and www), matrix.to, matrix: URIs and
    /// element-style web client links on `elementWebHosts`.
    public static func parse(_ string: String, elementWebHosts: [String] = defaultElementWebHosts) -> PsstLink? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = parsePsstLink(trimmed) {
            return link
        }
        if trimmed.lowercased().hasPrefix("matrix:") {
            return parseMatrixURI(trimmed)
        }
        
        guard let url = RawURL(trimmed), url.isHTTP else { return nil }
        // Input only: old matrix.to links and the psst web client's #/room/… links must keep opening.
        let isLegacyHost = url.host == "matrix.to"
        let isElementWebHost = elementWebHosts.contains { $0.lowercased() == url.host }
        guard isLegacyHost || isElementWebHost, let fragment = url.fragment else { return nil }
        return parseHashRoute(fragment)
    }
    
    // MARK: - Private

    private static func roomLink(_ identifiers: [String], via: [String]) -> PsstLink? {
        let room = identifiers[0]
        if identifiers.count == 1 {
            if room.hasPrefix("#") { return .init(id: .roomAlias(room)) }
            if room.hasPrefix("!") { return .init(id: .room(room), via: via) }
            return nil
        }
        let eventID = identifiers[1]
        if room.hasPrefix("#") { return .init(id: .eventOnRoomAlias(alias: room, eventID: eventID), via: via) }
        if room.hasPrefix("!") { return .init(id: .eventOnRoomID(roomID: room, eventID: eventID), via: via) }
        return nil
    }

    /// `#/@alice:x`, `#/%23room:x/$evt?via=…`, `#/room/!id:x`, `#/user/@alice:x`
    private static func parseHashRoute(_ percentEncodedFragment: String) -> PsstLink? {
        let (path, query) = splitQuery(percentEncodedFragment)
        var segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let first = segments.first, first == "room" || first == "user" {
            segments.removeFirst()
        }
        let identifiers = segments.compactMap { $0.removingPercentEncoding }
        guard identifiers.count == segments.count, !identifiers.isEmpty, identifiers.count <= 2 else { return nil }
        let via = viaServers(fromPercentEncodedQuery: query)

        let link: PsstLink?
        if identifiers[0].hasPrefix("@") {
            link = identifiers.count == 1 ? .init(id: .user(identifiers[0]), via: via) : nil
        } else {
            link = roomLink(identifiers, via: via)
        }
        return link.flatMap { $0.isValid ? $0 : nil }
    }

    /// MSC2312: `matrix:u/alice:x`, `matrix:r/room:x[/e/evt]`, `matrix:roomid/id:x[/e/evt]?via=…`
    private static func parseMatrixURI(_ string: String) -> PsstLink? {
        var rest = String(string.dropFirst("matrix:".count))
        var query: String?
        if let fragmentStart = rest.firstIndex(of: "#") {
            rest = String(rest[..<fragmentStart])
        }
        (rest, query) = splitQuery(rest)
        if rest.hasPrefix("//") { // authority is ignored
            let afterSlashes = rest.dropFirst(2)
            rest = afterSlashes.firstIndex(of: "/").map { String(afterSlashes[afterSlashes.index(after: $0)...]) } ?? ""
        } else if rest.hasPrefix("/") {
            rest.removeFirst()
        }

        let segments = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let decoded = segments.compactMap { $0.removingPercentEncoding }
        guard decoded.count == segments.count, decoded.count == 2 || decoded.count == 4 else { return nil }

        let via = viaServers(fromPercentEncodedQuery: query)
        var eventID: String?
        if decoded.count == 4 {
            guard decoded[2] == "e" || decoded[2] == "event", !decoded[3].isEmpty else { return nil }
            eventID = "$" + decoded[3]
        }

        let body = decoded[1]
        guard !body.isEmpty else { return nil }
        let link: PsstLink?
        switch decoded[0] {
        case "u", "user":
            link = eventID == nil ? .init(id: .user("@" + body), via: via) : nil
        case "r", "room":
            let alias = "#" + body
            link = eventID.map { .init(id: .eventOnRoomAlias(alias: alias, eventID: $0), via: via) } ?? .init(id: .roomAlias(alias), via: via)
        case "roomid":
            let roomID = "!" + body
            link = eventID.map { .init(id: .eventOnRoomID(roomID: roomID, eventID: $0), via: via) } ?? .init(id: .room(roomID), via: via)
        default:
            link = nil
        }
        return link.flatMap { $0.isValid ? $0 : nil }
    }

    private static func splitQuery(_ string: String) -> (String, String?) {
        guard let questionMark = string.firstIndex(of: "?") else { return (string, nil) }
        return (String(string[..<questionMark]), String(string[string.index(after: questionMark)...]))
    }

    private static func viaServers(fromPercentEncodedQuery query: String?) -> [String] {
        guard let query, !query.isEmpty else { return [] }
        return query.split(separator: "&").compactMap { pair -> String? in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "via" else { return nil }
            let value = String(parts[1]).removingPercentEncoding ?? ""
            return value.isEmpty ? nil : value
        }
    }
}

/// A lenient split of `scheme://authority/path?query#fragment`. Unlike URLComponents it accepts a raw `#` inside the
/// fragment (`https://matrix.to/#/#room:x`), which old links and pasted text contain.
struct RawURL {
    let scheme: String
    let host: String
    let path: String
    let query: String?
    let fragment: String?
    
    var isHTTP: Bool { scheme == "https" || scheme == "http" }
    
    init?(_ string: String) {
        guard let schemeEnd = string.range(of: "://") else { return nil }
        scheme = string[..<schemeEnd.lowerBound].lowercased()
        var rest = Substring(string[schemeEnd.upperBound...])
        
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = rest[..<hash]
        } else {
            fragment = nil
        }
        if let questionMark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: questionMark)...])
            rest = rest[..<questionMark]
        } else {
            query = nil
        }
        let authorityEnd = rest.firstIndex(of: "/") ?? rest.endIndex
        var authority = rest[..<authorityEnd]
        if let at = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: at)...]
        }
        if let colon = authority.lastIndex(of: ":"), !authority.hasSuffix("]") {
            authority = authority[..<colon]
        }
        guard !authority.isEmpty else { return nil }
        host = authority.lowercased()
        path = String(rest[authorityEnd...])
    }
}
