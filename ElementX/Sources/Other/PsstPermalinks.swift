//
// PSST (D111): psst links in the app — the bridge between the PsstLinks package (pure link logic, tested with
// `swift test` in Components/PsstLinks) and the Matrix Rust SDK types.
//
// SPDX-License-Identifier: AGPL-3.0-only
//
// - Every link the app creates or shows is https://psst.pro/u/… or https://psst.pro/r/… (never matrix.to).
// - Old links keep opening: matrix.to links and matrix: URIs still go through the SDK's `parseMatrixEntityFrom`;
//   psst.pro / www.psst.pro links (incl. the fragment form) are parsed by PsstLinks first.
// - Mention pills in the composer keep the matrix.to href inside formatted_body, see
//   Components/PsstLinks/Sources/PsstLinks/ComposerMentionHref.swift for the reason.
//

import Foundation
import MatrixRustSDK
import PsstLinks

nonisolated enum PsstPermalinks {
    // MARK: Building

    /// https://psst.pro/u/@alice:psst.pro, nil for a malformed user ID.
    static func userURL(_ userID: String) -> URL? {
        PsstLinks.userPermalink(userID).flatMap(URL.init(string:))
    }

    /// https://psst.pro/r/%23general:psst.pro, nil for a malformed alias.
    static func roomAliasURL(_ alias: String) -> URL? {
        PsstLinks.roomAliasPermalink(alias).flatMap(URL.init(string:))
    }

    /// Converts a permalink the SDK generated (e.g. `Room.matrixToPermalink()`, which computes the via servers) into
    /// the psst.pro link. Returns nil if the string is not a Matrix permalink.
    static func psstURL(convertingSDKPermalink permalink: String) -> URL? {
        guard let entity = matrixEntity(from: permalink) else { return nil }
        return PsstLinks.permalinkURL(for: PsstLink(entity))
    }

    /// The href of a composer mention pill (the documented matrix.to exception, see ComposerMentionHref.swift).
    static func composerMentionURL(userID: String) -> URL? {
        PsstLinks.composerMentionHref(userID: userID).flatMap(URL.init(string:))
    }
    
    /// The href of a composer room mention pill (the documented matrix.to exception, see ComposerMentionHref.swift).
    static func composerMentionURL(roomAlias: String) -> URL? {
        PsstLinks.composerMentionHref(roomAlias: roomAlias).flatMap(URL.init(string:))
    }
    
    // MARK: Parsing

    /// Like the SDK's `parseMatrixEntityFrom(uri:)`, but also accepts psst.pro links.
    static func matrixEntity(from uri: String) -> MatrixEntity? {
        if let link = PsstLinks.parsePsstLink(uri) {
            return MatrixEntity(link)
        }
        return parseMatrixEntityFrom(uri: uri)
    }

    /// Element-style web client links (`https://app.psst.pro/#/room/…`, `#/user/…`) on the given hosts.
    static func matrixEntity(fromElementWebURL uri: String, hosts: [String]) -> MatrixEntity? {
        PsstLinks.parse(uri, elementWebHosts: hosts).map { MatrixEntity($0) }
    }
}

// MARK: - Conversions

nonisolated extension MatrixEntity {
    init(_ link: PsstLink) {
        let id: MatrixId = switch link.id {
        case .user(let userID):
            .user(id: userID)
        case .room(let roomID):
            .room(id: roomID)
        case .roomAlias(let alias):
            .roomAlias(alias: alias)
        case .eventOnRoomID(let roomID, let eventID):
            .eventOnRoomId(roomId: roomID, eventId: eventID)
        case .eventOnRoomAlias(let alias, let eventID):
            .eventOnRoomAlias(alias: alias, eventId: eventID)
        }
        self.init(id: id, via: link.via)
    }
}

nonisolated extension PsstLink {
    init(_ entity: MatrixEntity) {
        let id: PsstLink.Identifier = switch entity.id {
        case .user(let userID):
            .user(userID)
        case .room(let roomID):
            .room(roomID)
        case .roomAlias(let alias):
            .roomAlias(alias)
        case .eventOnRoomId(let roomID, let eventID):
            .eventOnRoomID(roomID: roomID, eventID: eventID)
        case .eventOnRoomAlias(let alias, let eventID):
            .eventOnRoomAlias(alias: alias, eventID: eventID)
        }
        self.init(id: id, via: entity.via)
    }
}
