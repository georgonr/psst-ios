// PSST (L2-F): the custom names in effect on this device and the name resolution the app's hooks call.
//
// Thread-safe (a lock, no actor): the app reads it from nonisolated code — room summaries are built off the main actor,
// timeline items in detached tasks. Changes are announced with `didChangeNotification`, always posted on the main
// thread (main-actor Combine pipelines in the app subscribe to it).
//
// Precedence (see PsstNameResolver): my custom name > the name the person chose (room member / profile display name)
// > the Matrix ID. For a DM: a name the room itself was given > my custom name of the other person > the SDK's computed
// name.
import Foundation

public final class PsstNicknameStore: @unchecked Sendable {
    public static let shared = PsstNicknameStore()
    public static let didChangeNotification = Notification.Name("PsstNicknameStoreDidChange")

    private let lock = NSLock()
    private var accountID: String?
    private var copy = PsstNicknameLocalCopy()
    /// Original (non-custom) names seen by the app's hooks, for the profile screen.
    private var originals: [String: String] = [:]
    /// DM room ID → the other person, collected while building the room list (for search).
    private var directRooms: [String: String] = [:]
    private let directory: URL?

    /// - Parameter directory: where the local copy is kept (nil = in memory only, for tests and the gallery).
    public init(directory: URL? = PsstNicknameStore.defaultDirectory) {
        self.directory = directory
    }

    public static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("psst-contacts", isDirectory: true)
    }

    // MARK: Account

    /// Loads the local copy of the given account (a different account starts empty).
    public func configure(accountID: String) {
        let changed: Bool = lock.withLock {
            guard self.accountID != accountID else { return false }
            self.accountID = accountID
            copy = Self.load(fileURL(accountID)) ?? PsstNicknameLocalCopy()
            originals = [:]
            directRooms = [:]
            return true
        }
        if changed { postChange() }
    }

    public var currentAccountID: String? { lock.withLock { accountID } }

    // MARK: Reading (any thread)

    public var map: PsstNicknameMap { lock.withLock { copy.map } }
    public var localCopy: PsstNicknameLocalCopy { lock.withLock { copy } }

    public func nickname(for userID: String) -> String? {
        lock.withLock { copy.map.nickname(for: userID) }
    }

    /// Hook for every place that shows a person's name: the custom name if set, else `original`.
    public func displayName(for userID: String, original: String?) -> String? {
        guard let nickname = nickname(for: userID) else { return original }
        if let original, !original.isEmpty { noteOriginal(original, for: userID) }
        return nickname
    }

    /// Hook for a room's name: a DM (`isDM`, one other person, no room name of its own) shows my custom name.
    public func roomName(roomID: String, isDM: Bool, rawName: String?, heroIDs: [String], computedName: String?) -> String? {
        let other = PsstNameResolver.directPartner(isDM: isDM, heroIDs: heroIDs)
        lock.withLock {
            if let other { directRooms[roomID] = other } else { directRooms[roomID] = nil }
        }
        return PsstNameResolver.roomName(isDM: isDM, rawName: rawName, heroIDs: heroIDs, computedName: computedName, nicknames: map)
    }

    public func noteOriginal(_ name: String, for userID: String) {
        lock.withLock { originals[userID] = name }
    }

    public func originalName(for userID: String) -> String? {
        lock.withLock { originals[userID] }
    }

    /// DM rooms whose other person's custom name matches a room-list search (case and diacritics insensitive).
    public func directRoomIDs(matchingSearch query: String) -> Set<String> {
        let (rooms, map) = lock.withLock { (directRooms, copy.map) }
        return Set(rooms.compactMap { roomID, userID in
            guard let name = map.nickname(for: userID), PsstNameResolver.matches(name, query: query) else { return nil }
            return roomID
        })
    }

    public func isPrivateStoreRoom(_ roomID: String) -> Bool {
        lock.withLock { copy.roomID == roomID }
    }

    // MARK: Writing (used by PsstNicknameSync)

    /// Applies a local edit; returns the new map.
    @discardableResult
    public func setLocal(_ name: String?, for userID: String, now: UInt64) -> PsstNicknameMap {
        let map: PsstNicknameMap = lock.withLock {
            copy.map.set(name, for: userID, at: now)
            copy.needsPublish = true
            persistLocked()
            return copy.map
        }
        postChange()
        return map
    }

    /// Merges a snapshot from the private room; returns the merged map.
    @discardableResult
    public func merge(_ remote: PsstNicknameMap) -> PsstNicknameMap {
        let (before, after): (PsstNicknameMap, PsstNicknameMap) = lock.withLock {
            let before = copy.map
            copy.map = copy.map.merged(with: remote)
            if copy.map != before { persistLocked() }
            return (before, copy.map)
        }
        if before != after { postChange() }
        return after
    }

    public func setNeedsPublish(_ value: Bool) {
        lock.withLock {
            guard copy.needsPublish != value else { return }
            copy.needsPublish = value
            persistLocked()
        }
    }

    public func setRoomID(_ roomID: String?) {
        let changed: Bool = lock.withLock {
            guard copy.roomID != roomID else { return false }
            copy.roomID = roomID
            persistLocked()
            return true
        }
        if changed { postChange() }
    }

    /// For the gallery and tests.
    public func replace(with copy: PsstNicknameLocalCopy) {
        lock.withLock { self.copy = copy }
        postChange()
    }

    // MARK: Persistence

    private func fileURL(_ accountID: String) -> URL? {
        let safe = accountID.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory?.appendingPathComponent("nicknames-\(safe).json")
    }

    private static func load(_ url: URL?) -> PsstNicknameLocalCopy? {
        guard let url else { return nil }
        return PsstNicknameLocalCopy.decode(try? Data(contentsOf: url))
    }

    /// Call with the lock held. The file is protected by iOS Data Protection (readable after the first unlock, as
    /// the app needs the names in background refreshes).
    private func persistLocked() {
        guard let accountID, let url = fileURL(accountID) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? copy.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? copy.encoded().write(to: url, options: [.atomic])
        #endif
    }

    private func postChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }
        }
    }
}

// MARK: - Resolution rules (pure)

public enum PsstNameResolver {
    /// The person's name: custom name > their own display name > Matrix ID.
    public static func personName(userID: String, displayName: String?, nicknames: PsstNicknameMap) -> String {
        if let nickname = nicknames.nickname(for: userID) { return nickname }
        if let displayName, !displayName.isEmpty { return displayName }
        return userID
    }

    /// The other person of a 1:1 DM (nil for groups and DMs with several people).
    public static func directPartner(isDM: Bool, heroIDs: [String]) -> String? {
        guard isDM, heroIDs.count == 1 else { return nil }
        return heroIDs[0]
    }

    /// A room's shown name: a room name set explicitly always wins (everybody chose it); a 1:1 DM without one shows my
    /// custom name of the other person; otherwise the SDK's computed name.
    public static func roomName(isDM: Bool, rawName: String?, heroIDs: [String], computedName: String?,
                                nicknames: PsstNicknameMap) -> String? {
        if let rawName, !rawName.trimmingCharacters(in: .whitespaces).isEmpty { return computedName ?? rawName }
        guard let partner = directPartner(isDM: isDM, heroIDs: heroIDs), let nickname = nicknames.nickname(for: partner) else {
            return computedName
        }
        return nickname
    }

    public static func matches(_ name: String, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return false }
        return name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
