//
// PSST (D111): psst links.
//
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// A Matrix entity a link points to, independent of the link format (psst.pro, old permalinks, matrix: …).
public struct PsstLink: Hashable, Sendable {
    public enum Identifier: Hashable, Sendable {
        /// `@alice:psst.pro`
        case user(String)
        /// `!AbCd:psst.pro` (room version 12 room IDs have no server part, `!AbCd`)
        case room(String)
        /// `#general:psst.pro`
        case roomAlias(String)
        /// `!AbCd:psst.pro` + `$evtId`
        case eventOnRoomID(roomID: String, eventID: String)
        /// `#general:psst.pro` + `$evtId`
        case eventOnRoomAlias(alias: String, eventID: String)
    }

    public var id: Identifier
    /// Servers to join / look up a room through (`via` parameters).
    public var via: [String]
    /// PSST (R-2701): a community link (`/c/…`): the room is expected to be a space and opens as a community preview.
    /// `/r/` links to a space open the same preview (the room type decides, not the link), so this is only a hint.
    public var isCommunity: Bool

    public init(id: Identifier, via: [String] = [], isCommunity: Bool = false) {
        self.id = id
        self.via = via
        self.isCommunity = isCommunity
    }

    public static func user(_ userID: String) -> PsstLink {
        .init(id: .user(userID))
    }

    public static func roomAlias(_ alias: String) -> PsstLink {
        .init(id: .roomAlias(alias))
    }

    public static func room(_ roomID: String, via: [String] = []) -> PsstLink {
        .init(id: .room(roomID), via: via)
    }

    public static func event(_ eventID: String, inRoom roomID: String, via: [String] = []) -> PsstLink {
        .init(id: .eventOnRoomID(roomID: roomID, eventID: eventID), via: via)
    }

    public static func event(_ eventID: String, inRoomAlias alias: String) -> PsstLink {
        .init(id: .eventOnRoomAlias(alias: alias, eventID: eventID))
    }

    /// PSST (R-2701): a community (space) by room ID or alias.
    public static func community(_ spaceIDOrAlias: String, via: [String] = []) -> PsstLink {
        .init(id: spaceIDOrAlias.hasPrefix("#") ? .roomAlias(spaceIDOrAlias) : .room(spaceIDOrAlias), via: via, isCommunity: true)
    }

    /// Whether every identifier has the right sigil (and a server part where Matrix requires one).
    public var isValid: Bool {
        switch id {
        case .user(let userID):
            PsstLinkIdentifiers.isUserID(userID)
        case .room(let roomID):
            PsstLinkIdentifiers.isRoomID(roomID)
        case .roomAlias(let alias):
            PsstLinkIdentifiers.isRoomAlias(alias)
        case .eventOnRoomID(let roomID, let eventID):
            PsstLinkIdentifiers.isRoomID(roomID) && PsstLinkIdentifiers.isEventID(eventID)
        case .eventOnRoomAlias(let alias, let eventID):
            PsstLinkIdentifiers.isRoomAlias(alias) && PsstLinkIdentifiers.isEventID(eventID)
        }
    }
}

/// Sigil / shape checks, deliberately as lenient as the Matrix spec allows (historical user IDs, v12 room IDs).
enum PsstLinkIdentifiers {
    static func isUserID(_ value: String) -> Bool {
        hasSigil("@", value, requiresServer: true)
    }

    static func isRoomID(_ value: String) -> Bool {
        hasSigil("!", value, requiresServer: false)
    }

    static func isRoomAlias(_ value: String) -> Bool {
        hasSigil("#", value, requiresServer: true)
    }

    static func isEventID(_ value: String) -> Bool {
        hasSigil("$", value, requiresServer: false)
    }

    private static func hasSigil(_ sigil: Character, _ value: String, requiresServer: Bool) -> Bool {
        guard value.first == sigil, value.count > 1, value.count <= 255 else { return false }
        guard !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false } // "/" is allowed (historical user IDs, v3 base64 event IDs)
        guard requiresServer else { return true }
        guard let colon = value.firstIndex(of: ":") else { return false }
        let localpart = value[value.index(after: value.startIndex)..<colon]
        let server = value[value.index(after: colon)...]
        return !localpart.isEmpty && !server.isEmpty
    }
}
