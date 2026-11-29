// PSST (L2-B): chat folders (Priečinky) — model, rules and the account data codec.
//
// Account data `eu.macet.psst.folders` (global, synced to all the user's devices; NOT end-to-end encrypted, so it
// only ever holds folder names, rule flags and room IDs — never message content):
//
//   {
//     "version": 1,
//     "folders": [
//       { "id": "6F0…", "name": "Work", "emoji": "💼",
//         "include": { "room_ids": ["!a:psst.pro"], "direct": false, "groups": true, "channels": false },
//         "exclude": { "room_ids": ["!b:psst.pro"], "read": false, "muted": true } }
//     ]
//   }
//
// The array order is the tab order. Unknown keys are ignored when reading; a document with a newer `version` is shown
// but never overwritten (read-only) so that an older app can't destroy what a newer one wrote.
import Foundation

public enum PsstOrganizeEventType {
    public static let folders = "eu.macet.psst.folders"
    public static let savedMessages = "eu.macet.psst.saved_messages"
    public static let noForward = "eu.macet.psst.no_forward"
    /// Room state that marks a channel (built by the channels feature); only its presence is used here.
    public static let channel = "eu.macet.psst.channel"
}

public struct PsstFolder: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var emoji: String?

    /// Explicitly included chats (shown whatever the type rules say, unless also excluded).
    public var includedRoomIDs: [String]
    public var includeDirect: Bool
    public var includeGroups: Bool
    public var includeChannels: Bool

    /// Explicitly excluded chats (always win).
    public var excludedRoomIDs: [String]
    /// "Exclude read" — only chats with unread messages are shown.
    public var excludeRead: Bool
    public var excludeMuted: Bool

    public init(id: String = UUID().uuidString,
                name: String,
                emoji: String? = nil,
                includedRoomIDs: [String] = [],
                includeDirect: Bool = false,
                includeGroups: Bool = false,
                includeChannels: Bool = false,
                excludedRoomIDs: [String] = [],
                excludeRead: Bool = false,
                excludeMuted: Bool = false) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.includedRoomIDs = includedRoomIDs
        self.includeDirect = includeDirect
        self.includeGroups = includeGroups
        self.includeChannels = includeChannels
        self.excludedRoomIDs = excludedRoomIDs
        self.excludeRead = excludeRead
        self.excludeMuted = excludeMuted
    }

    /// A folder must include something, otherwise it would always be empty.
    public var hasInclusionRule: Bool {
        includeDirect || includeGroups || includeChannels || !includedRoomIDs.isEmpty
    }

    public var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasInclusionRule
    }

    public var usesChannelRule: Bool { includeChannels }

    public var title: String {
        if let emoji, !emoji.isEmpty { return "\(emoji) \(name)" }
        return name
    }
}

// MARK: - Chats and matching

/// What the rules need to know about a chat (filled in by the app from the room list summaries).
public struct PsstChatInfo: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case direct
        case group
        case channel
        /// The personal "Saved" room — only shown in a folder when included explicitly.
        case saved
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var isUnread: Bool
    public var isMuted: Bool
    public var isJoined: Bool

    public init(id: String, name: String, kind: Kind, isUnread: Bool = false, isMuted: Bool = false, isJoined: Bool = true) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isUnread = isUnread
        self.isMuted = isMuted
        self.isJoined = isJoined
    }
}

public extension PsstFolder {
    /// Whether the chat belongs into this folder.
    ///
    /// 1. explicitly excluded → no; not joined (invites) → no;
    /// 2. explicitly included or matching a type rule (DMs, groups, channels) → candidate;
    /// 3. "exclude read" and "exclude muted" then apply to every candidate, also the explicitly included ones
    ///    (an "Unread" folder that keeps showing read chats would be confusing).
    func contains(_ chat: PsstChatInfo) -> Bool {
        guard chat.isJoined, !excludedRoomIDs.contains(chat.id) else { return false }

        let typeMatch: Bool = switch chat.kind {
        case .direct: includeDirect
        case .group: includeGroups
        case .channel: includeChannels
        case .saved: false
        }
        guard typeMatch || includedRoomIDs.contains(chat.id) else { return false }

        if excludeRead, !chat.isUnread { return false }
        if excludeMuted, chat.isMuted { return false }
        return true
    }

    func roomIDs(in chats: [PsstChatInfo]) -> Set<String> {
        Set(chats.lazy.filter { contains($0) }.map(\.id))
    }
}

// MARK: - Folder set and codec

public struct PsstFolderSet: Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumFolderCount = 20

    public var version: Int
    public var folders: [PsstFolder]

    public init(version: Int = PsstFolderSet.currentVersion, folders: [PsstFolder] = []) {
        self.version = version
        self.folders = folders
    }

    /// Written by a newer app: shown, but not changed by this one.
    public var isReadOnly: Bool { version > Self.currentVersion }

    public enum DecodingError: Error, Equatable {
        case notJSON
        case missingFolders
    }

    public static func decode(_ json: String) throws(DecodingError) -> PsstFolderSet {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw .notJSON
        }
        let version = (object["version"] as? NSNumber)?.intValue ?? 1
        guard let rawFolders = object["folders"] as? [Any] else { throw .missingFolders }

        var seen = Set<String>()
        var folders: [PsstFolder] = []
        for case let raw as [String: Any] in rawFolders {
            guard let id = raw["id"] as? String, !id.isEmpty, !seen.contains(id),
                  let name = raw["name"] as? String else { continue }
            seen.insert(id)
            let include = raw["include"] as? [String: Any] ?? [:]
            let exclude = raw["exclude"] as? [String: Any] ?? [:]
            folders.append(PsstFolder(id: id,
                                      name: name,
                                      emoji: (raw["emoji"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                      includedRoomIDs: roomIDs(include["room_ids"]),
                                      includeDirect: bool(include["direct"]),
                                      includeGroups: bool(include["groups"]),
                                      includeChannels: bool(include["channels"]),
                                      excludedRoomIDs: roomIDs(exclude["room_ids"]),
                                      excludeRead: bool(exclude["read"]),
                                      excludeMuted: bool(exclude["muted"])))
        }
        return PsstFolderSet(version: version, folders: folders)
    }

    /// Canonical JSON (sorted keys) for `setAccountData`.
    public func encoded() -> String {
        let object: [String: Any] = [
            "version": max(version, Self.currentVersion),
            "folders": folders.map { folder -> [String: Any] in
                var entry: [String: Any] = [
                    "id": folder.id,
                    "name": folder.name,
                    "include": ["room_ids": folder.includedRoomIDs,
                                "direct": folder.includeDirect,
                                "groups": folder.includeGroups,
                                "channels": folder.includeChannels] as [String: Any],
                    "exclude": ["room_ids": folder.excludedRoomIDs,
                                "read": folder.excludeRead,
                                "muted": folder.excludeMuted] as [String: Any]
                ]
                if let emoji = folder.emoji, !emoji.isEmpty { entry["emoji"] = emoji }
                return entry
            }
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return #"{"folders":[],"version":1}"#
        }
        return string
    }

    private static func bool(_ value: Any?) -> Bool {
        (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
    }

    private static func roomIDs(_ value: Any?) -> [String] {
        var seen = Set<String>()
        return ((value as? [Any]) ?? []).compactMap { $0 as? String }.filter { $0.hasPrefix("!") && seen.insert($0).inserted }
    }
}

// MARK: - Editing

public extension PsstFolderSet {
    mutating func upsert(_ folder: PsstFolder) {
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index] = folder
        } else if folders.count < Self.maximumFolderCount {
            folders.append(folder)
        }
    }

    mutating func delete(id: String) {
        folders.removeAll { $0.id == id }
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        // Same semantics as SwiftUI's `onMove` / Array.move(fromOffsets:toOffset:), without importing SwiftUI here.
        let moving = source.sorted().map { folders[$0] }
        let insertionIndex = destination - source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { folders.remove(at: index) }
        folders.insert(contentsOf: moving, at: max(0, min(insertionIndex, folders.count)))
    }

    /// Removes room IDs of rooms the user left — keeps the account data small. Only rooms known to be gone are removed.
    mutating func prune(leftRoomIDs: Set<String>) {
        guard !leftRoomIDs.isEmpty else { return }
        for index in folders.indices {
            folders[index].includedRoomIDs.removeAll { leftRoomIDs.contains($0) }
            folders[index].excludedRoomIDs.removeAll { leftRoomIDs.contains($0) }
        }
    }
}
