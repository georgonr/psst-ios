// PSST (L2-D): the local store of scheduled messages — one JSON file in Application Support/psst-tools with
// complete Data Protection, excluded from backups. In encrypted rooms the scheduled text exists only here.
import Foundation

public final class ScheduledMessageStore: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var messages: [ScheduledMessage]
    /// Set when the file exists but could not be read (phone locked: complete protection). Nothing is written then,
    /// so the unreadable file is never overwritten with an empty list.
    public private(set) var isUnavailable = false

    /// `url` nil = in memory only (tests, gallery).
    public init(url: URL?) {
        self.url = url
        messages = []
        reload()
    }

    /// The store used by the app: Application Support/psst-tools/scheduled-messages.json.
    public static func appStore() -> ScheduledMessageStore {
        let url = try? ProtectedStorage.directory().appendingPathComponent("scheduled-messages.json")
        return ScheduledMessageStore(url: url)
    }

    public func reload() {
        lock.withLock {
            guard let url else { return }
            guard FileManager.default.fileExists(atPath: url.path) else {
                messages = []
                isUnavailable = false
                return
            }
            do {
                let data = try Data(contentsOf: url)
                messages = try Self.decoder.decode([ScheduledMessage].self, from: data)
                isUnavailable = false
            } catch {
                isUnavailable = true
            }
        }
    }

    public func all(accountID: String? = nil) -> [ScheduledMessage] {
        lock.withLock {
            messages.filter { accountID == nil || $0.accountID == accountID }
        }
    }

    public func messages(roomID: String, accountID: String) -> [ScheduledMessage] {
        all(accountID: accountID).filter { $0.roomID == roomID }
    }

    public func message(id: UUID) -> ScheduledMessage? {
        lock.withLock { messages.first { $0.id == id } }
    }

    @discardableResult
    public func upsert(_ message: ScheduledMessage) -> Bool {
        lock.withLock {
            if let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index] = message
            } else {
                messages.append(message)
            }
            return saveLocked()
        }
    }

    @discardableResult
    public func remove(id: UUID) -> Bool {
        lock.withLock {
            messages.removeAll { $0.id == id }
            return saveLocked()
        }
    }

    /// Device-mode messages whose next occurrence is due at `now`.
    public func due(at now: Date, calendar: Calendar) -> [ScheduledMessage] {
        all().filter { $0.mode == .device && ($0.nextDate(calendar: calendar).map { $0 <= now } ?? false) }
    }

    private func saveLocked() -> Bool {
        guard let url else { return true }
        guard !isUnavailable else { return false }
        do {
            try ProtectedStorage.write(try Self.encoder.encode(messages), to: url)
            return true
        } catch {
            return false
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
