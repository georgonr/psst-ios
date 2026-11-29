// PSST (L2-D): feeds the index from the timeline items the app decrypted. Runs on a serial background queue,
// remembers what it already wrote (timeline updates repeat the same items), opens the index lazily and simply skips
// while the file is unavailable (phone locked: complete protection).
import Foundation

public enum SearchFeedItem: Sendable, Equatable {
    case message(IndexedMessage)
    /// The event was redacted (or its content disappeared): remove it from the index.
    case removed(eventID: String)
}

public enum PsstSearchSettings {
    private static let enabledKey = "psstTools.search.enabled"
    private static let backfillKey = "psstTools.search.backfill"

    /// Local search index on (default) / off. Off also deletes the index.
    public static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Background backfill of the recent history of every joined room (default off).
    public static var isBackfillEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: backfillKey) }
        set { UserDefaults.standard.set(newValue, forKey: backfillKey) }
    }
}

public final class SearchIndexFeeder: @unchecked Sendable {
    public static let shared = SearchIndexFeeder()

    private let queue = DispatchQueue(label: "psst-tools.search-index", qos: .utility)
    private var indexes: [String: MessageSearchIndex] = [:]
    /// eventID → fingerprint of the last written content, per account.
    private var written: [String: [String: Int]] = [:]
    private let makeIndex: @Sendable (String) throws -> MessageSearchIndex

    public init(makeIndex: @escaping @Sendable (String) throws -> MessageSearchIndex = { try MessageSearchIndex(url: MessageSearchIndex.appIndexURL(accountID: $0)) }) {
        self.makeIndex = makeIndex
    }

    /// The account's index (opened on first use), nil while it can't be opened.
    public func index(accountID: String) -> MessageSearchIndex? {
        queue.sync { openLocked(accountID) }
    }

    public func feed(accountID: String, items: [SearchFeedItem]) {
        guard PsstSearchSettings.isEnabled, !items.isEmpty else { return }
        queue.async { [self] in
            guard let index = openLocked(accountID) else { return }
            var known = written[accountID] ?? [:]
            var upserts: [IndexedMessage] = []
            var removals: [String] = []
            for item in items {
                switch item {
                case .message(let message):
                    var hasher = Hasher()
                    hasher.combine(message.body)
                    hasher.combine(message.kind)
                    hasher.combine(message.roomName)
                    hasher.combine(message.senderName)
                    let fingerprint = hasher.finalize()
                    guard known[message.eventID] != fingerprint else { continue }
                    known[message.eventID] = fingerprint
                    upserts.append(message)
                case .removed(let eventID):
                    guard known[eventID] != 0 else { continue }
                    known[eventID] = 0
                    removals.append(eventID)
                }
            }
            if known.count > 50_000 { known = [:] } // memory bound; the index itself dedupes too
            written[accountID] = known
            index.upsert(upserts)
            index.remove(eventIDs: removals)
        }
    }

    /// Removes a whole room (e.g. disappearing messages switched on: their text must not outlive them here).
    public func removeRoom(accountID: String, roomID: String) {
        queue.async { [self] in
            openLocked(accountID)?.removeRoom(roomID)
            written[accountID] = [:]
        }
    }

    /// PSST (L2-E): "Clear history" — removes the room's messages up to the cutoff (ms). Newer ones stay.
    public func removeRoom(accountID: String, roomID: String, upTo timestampMilliseconds: UInt64) {
        queue.async { [self] in
            openLocked(accountID)?.removeRoom(roomID, upTo: timestampMilliseconds)
            written[accountID] = [:]
        }
    }

    /// Waits until everything fed so far is written (tests, backfill progress).
    public func flush() {
        queue.sync {}
    }

    /// Deletes the account's index (search switched off, or "delete index").
    public func wipe(accountID: String) {
        queue.sync {
            openLocked(accountID)?.wipe()
            written[accountID] = [:]
        }
    }

    private func openLocked(_ accountID: String) -> MessageSearchIndex? {
        if let index = indexes[accountID] { return index }
        guard let index = try? makeIndex(accountID) else { return nil }
        indexes[accountID] = index
        return index
    }
}
