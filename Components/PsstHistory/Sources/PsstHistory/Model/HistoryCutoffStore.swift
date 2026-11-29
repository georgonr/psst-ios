// PSST (L2-E): the cutoffs known on this phone, per room, persisted in UserDefaults so that cleared messages stay
// hidden after a restart and offline. A cutoff only moves forward (a newer clear replaces an older one).
import Foundation

public final class HistoryCutoffStore: @unchecked Sendable {
    public static let shared = HistoryCutoffStore(defaults: .standard)

    /// Posted on the main thread with the room ID as `object` whenever a room's cutoff advanced.
    public static let didChangeNotification = Notification.Name("PsstHistoryCutoffStoreDidChange")

    private static let defaultsKey = "psstHistoryCutoffs"

    private let lock = NSLock()
    private var cutoffs: [String: HistoryClearedMarker]
    private let defaults: UserDefaults?
    /// Called (on the thread of the change) when a room's cutoff advanced: the app removes local copies there
    /// (search index rows before the cutoff).
    private var advanceHandler: (@Sendable (_ roomID: String, _ marker: HistoryClearedMarker) -> Void)?

    /// `defaults` nil = in memory only (tests, gallery).
    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: HistoryClearedMarker].self, from: data) {
            cutoffs = decoded
        } else {
            cutoffs = [:]
        }
    }

    public func setAdvanceHandler(_ handler: (@Sendable (_ roomID: String, _ marker: HistoryClearedMarker) -> Void)?) {
        lock.withLock { advanceHandler = handler }
    }

    public func marker(for roomID: String) -> HistoryClearedMarker? {
        lock.withLock { cutoffs[roomID] }
    }

    public var all: [String: HistoryClearedMarker] {
        lock.withLock { cutoffs }
    }

    /// Applies a marker (own clear, room account data, index). Returns true when the room's cutoff advanced.
    @discardableResult
    public func apply(roomID: String, marker: HistoryClearedMarker) -> Bool {
        let (advanced, handler, snapshot) = lock.withLock { () -> (Bool, (@Sendable (String, HistoryClearedMarker) -> Void)?, [String: HistoryClearedMarker]) in
            let old = cutoffs[roomID]
            let merged = marker.merged(with: old)
            guard merged.clearedBeforeTimestamp > (old?.clearedBeforeTimestamp ?? 0) || (old == nil) else {
                return (false, nil, [:])
            }
            cutoffs[roomID] = merged
            return (true, advanceHandler, cutoffs)
        }
        guard advanced else { return false }
        if let defaults, let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        handler?(roomID, self.marker(for: roomID) ?? marker)
        Self.postOnMain(roomID)
        return true
    }

    /// Forgets everything (sign out).
    public func reset() {
        lock.withLock { cutoffs = [:] }
        defaults?.removeObject(forKey: Self.defaultsKey)
    }

    /// Observers are main-actor view models whose Combine pipelines must never run on another thread.
    static func postOnMain(_ roomID: String) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: didChangeNotification, object: roomID)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didChangeNotification, object: roomID)
            }
        }
    }
}
