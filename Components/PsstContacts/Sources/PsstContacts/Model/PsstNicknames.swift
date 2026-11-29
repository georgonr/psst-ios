// PSST (L2-F): custom contact names — the map, its per-entry merge rule and input validation.
//
// Every entry carries the time (ms since 1970) of the edit that produced it. "Restore original name" is an entry
// without a name (a tombstone), so that a removal made on one device wins over an older name on another device.
// Merging two maps keeps, per user, the entry with the newer timestamp (ties: the entry with a name wins over a
// tombstone, then the lexicographically larger name) — commutative, associative and idempotent, so every device
// converges on the same map whatever order the snapshots arrive in.
import Foundation

public struct PsstNicknameEntry: Equatable, Hashable, Sendable {
    /// The custom name; nil = the user restored the original name.
    public var name: String?
    /// When this entry was edited (ms since 1970).
    public var timestamp: UInt64

    public init(name: String?, timestamp: UInt64) {
        self.name = name
        self.timestamp = timestamp
    }

    /// The entry that wins when two devices edited the same contact.
    public static func winner(_ lhs: PsstNicknameEntry, _ rhs: PsstNicknameEntry) -> PsstNicknameEntry {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp ? lhs : rhs }
        switch (lhs.name, rhs.name) {
        case (nil, nil): return lhs
        case (_?, nil): return lhs
        case (nil, _?): return rhs
        case let (l?, r?): return l >= r ? lhs : rhs
        }
    }
}

public struct PsstNicknameMap: Equatable, Sendable {
    /// Matrix user ID → entry (incl. tombstones).
    public private(set) var entries: [String: PsstNicknameEntry]

    public init(entries: [String: PsstNicknameEntry] = [:]) {
        self.entries = entries.filter { PsstNicknameMap.isUserID($0.key) }
    }

    public static let empty = PsstNicknameMap()

    /// The custom names in effect (tombstones left out).
    public var names: [String: String] {
        entries.compactMapValues(\.name)
    }

    public func nickname(for userID: String) -> String? {
        entries[userID]?.name
    }

    /// The newest edit in the map (0 when empty).
    public var updatedTimestamp: UInt64 {
        entries.values.map(\.timestamp).max() ?? 0
    }

    /// Sets (or, with nil / blank, restores) a name. The timestamp is bumped past the current entry so that a local
    /// edit always wins over what this device already knows, even with a skewed clock.
    public mutating func set(_ name: String?, for userID: String, at now: UInt64) {
        guard Self.isUserID(userID) else { return }
        let cleaned = name.flatMap(PsstNicknameValidation.normalized)
        let timestamp = max(now, (entries[userID]?.timestamp ?? 0) + 1)
        entries[userID] = PsstNicknameEntry(name: cleaned, timestamp: timestamp)
    }

    public func merged(with other: PsstNicknameMap) -> PsstNicknameMap {
        var result = entries
        for (userID, entry) in other.entries {
            result[userID] = result[userID].map { PsstNicknameEntry.winner($0, entry) } ?? entry
        }
        return PsstNicknameMap(entries: result)
    }

    /// True when `self` has something `other` lacks or has older — i.e. publishing `self` would teach `other` news.
    public func hasNews(comparedTo other: PsstNicknameMap) -> Bool {
        other.merged(with: self) != other
    }

    static func isUserID(_ value: String) -> Bool {
        value.hasPrefix("@") && value.contains(":") && value.count <= 255
    }
}

public enum PsstNicknameValidation {
    public static let maxLength = 64

    /// Trimmed, whitespace runs collapsed, control characters removed; nil when nothing is left.
    public static func normalized(_ input: String) -> String? {
        let scalars = input.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let collapsed = String(String.UnicodeScalarView(scalars))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maxLength))
    }

    public static func isTooLong(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).count > maxLength
    }
}
