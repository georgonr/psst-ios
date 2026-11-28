// PSST (L2-B): "No forwarding / saving" (Zákaz preposielania) — room state `eu.macet.psst.no_forward`,
// state key "", content {"enabled": true|false}. Only members whose power level allows sending that state event
// (room admins by default: state events need `state_default` = 50) may change it.
//
// When it is on, psst apps hide forward, copy, save media, share and "Save to Saved" for the messages of that room.
// It is a courtesy restriction only: it can't stop screenshots (pair it with screen protection) and other Matrix
// clients ignore it — the texts say so (org_nf_explanation).
import Foundation

public enum PsstNoForwardContent {
    public static func isEnabled(json: String?) -> Bool {
        guard let data = json?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return false
        }
        return isEnabled(object)
    }

    public static func isEnabled(_ content: [String: Any]) -> Bool {
        (content["enabled"] as? Bool) ?? (content["enabled"] as? NSNumber)?.boolValue ?? false
    }

    public static func json(enabled: Bool) -> String {
        enabled ? #"{"enabled":true}"# : #"{"enabled":false}"#
    }

    /// The timeline line for the state event.
    public static func timelineText(contentJSON: String?, senderName: String) -> String {
        timelineText(enabled: isEnabled(json: contentJSON), senderName: senderName)
    }

    public static func timelineText(content: [String: Any], senderName: String) -> String {
        timelineText(enabled: isEnabled(content), senderName: senderName)
    }

    static func timelineText(enabled: Bool, senderName: String) -> String {
        enabled ? PsstOrganizeL10n.tr("org_nf_state_on", senderName) : PsstOrganizeL10n.tr("org_nf_state_off", senderName)
    }
}

/// The message actions a room with no-forwarding turned on takes away.
public enum PsstRestrictedAction: String, CaseIterable, Sendable {
    case forward
    case copyText
    case copyCaption
    case saveMedia
    case shareMedia
    case translate
    case saveToSaved
}

public enum PsstNoForwardPolicy {
    public static func isAllowed(_ action: PsstRestrictedAction, noForward: Bool) -> Bool {
        !noForward
    }
}

/// Thread-safe per-room store of the setting, persisted in UserDefaults so that it holds offline too.
public final class PsstNoForwardStore: @unchecked Sendable {
    public static let shared = PsstNoForwardStore(defaults: .standard)

    /// Posted on the main thread with the room ID as `object` whenever a room's value changes (SDK listeners call
    /// `apply` on their own threads; main-actor observers must never be called from those).
    public static let didChangeNotification = Notification.Name("PsstNoForwardStoreDidChange")

    private struct Entry: Codable, Equatable {
        var enabled: Bool
        var timestamp: UInt64
    }

    private static let defaultsKey = "psstNoForward"
    private let lock = NSLock()
    private var entries: [String: Entry]
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    public func isEnabled(_ roomID: String) -> Bool {
        lock.withLock { entries[roomID]?.enabled ?? false }
    }

    /// `timestamp` 0 = current state from a direct read (always wins); otherwise only events at least as new as the
    /// known one are applied, so that an old event seen in the timeline can't override a newer one.
    public func apply(roomID: String, enabled: Bool, timestamp: UInt64) {
        let changed = lock.withLock { () -> Bool in
            let old = entries[roomID]
            if timestamp != 0, let old, timestamp < old.timestamp { return false }
            let new = Entry(enabled: enabled, timestamp: timestamp == 0 ? (old?.timestamp ?? 0) : timestamp)
            entries[roomID] = new
            return old?.enabled != enabled
        }
        persist()
        guard changed else { return }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: roomID)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: roomID)
            }
        }
    }

    private func persist() {
        let snapshot = lock.withLock { entries }
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
