// PSST (R-2701 F): which rooms are PTT rooms (hidden from every room list, search and forward target) and which PTT room
// belongs to which parent. Rooms are classified once from their `m.room.create` type (a room's type never changes);
// the result is kept on the device so lists never show a PTT room even for a moment after a relaunch.
import Foundation

public final class PsstPTTRoomRegistry: @unchecked Sendable {
    public static let shared = PsstPTTRoomRegistry(defaults: .standard)

    /// Posted (on any thread) when a room was newly found to be a PTT room.
    public static let didChangeNotification = Notification.Name("PsstPTTRoomRegistryDidChange")

    private enum Key {
        static let pttRooms = "psst.ptt.rooms"
        static let otherRooms = "psst.ptt.otherRooms"
        static let parents = "psst.ptt.parents"
    }

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private var pttRooms: Set<String>
    private var otherRooms: Set<String>
    /// Parent room ID → PTT room ID, remembered so turning the walkie-talkie on again reuses the room.
    private var parents: [String: String]

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        pttRooms = Set(defaults?.stringArray(forKey: Key.pttRooms) ?? [])
        otherRooms = Set(defaults?.stringArray(forKey: Key.otherRooms) ?? [])
        parents = (defaults?.dictionary(forKey: Key.parents) as? [String: String]) ?? [:]
    }

    public func isPTTRoom(_ roomID: String) -> Bool {
        lock.withLock { pttRooms.contains(roomID) }
    }

    /// `true` until the room's create type has been read once.
    public func needsClassification(_ roomID: String) -> Bool {
        lock.withLock { !pttRooms.contains(roomID) && !otherRooms.contains(roomID) }
    }

    /// Records the create content of a room (`m.room.create` JSON).
    public func classify(_ roomID: String, createContentJSON: String) {
        if PsstPTTSpecs.isPTTRoomCreateContent(createContentJSON) {
            markPTTRoom(roomID)
        } else {
            lock.withLock {
                guard otherRooms.insert(roomID).inserted else { return }
                defaults?.set(Array(otherRooms), forKey: Key.otherRooms)
            }
        }
    }

    public func markPTTRoom(_ roomID: String, parentRoomID: String? = nil) {
        let isNew: Bool = lock.withLock {
            var changed = false
            if pttRooms.insert(roomID).inserted {
                changed = true
                otherRooms.remove(roomID)
                defaults?.set(Array(pttRooms), forKey: Key.pttRooms)
                defaults?.set(Array(otherRooms), forKey: Key.otherRooms)
            }
            if let parentRoomID, parents[parentRoomID] != roomID {
                parents[parentRoomID] = roomID
                defaults?.set(parents, forKey: Key.parents)
            }
            return changed
        }
        if isNew {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    public func pttRoom(forParent parentRoomID: String) -> String? {
        lock.withLock { parents[parentRoomID] }
    }

    /// PSST (R-2701-UX A0.4): every parent → PTT room pair remembered on this device (to leave PTT rooms of left parents).
    public func parentPairs() -> [String: String] {
        lock.withLock { parents }
    }

    /// The list without PTT rooms.
    public func withoutPTTRooms<Item>(_ items: [Item], id: (Item) -> String) -> [Item] {
        let hidden = lock.withLock { pttRooms }
        guard !hidden.isEmpty else { return items }
        return items.filter { !hidden.contains(id($0)) }
    }
}
