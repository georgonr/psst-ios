// PSST (L2-F): keeps the custom names in sync with the private encrypted room (see PsstNicknameCodec.swift).
//
// - The local copy is used at once (also offline and on a fresh device whose keys have not arrived yet).
// - A snapshot from the room is merged entry by entry (PsstNicknameMap.merged); when this device knows something the
//   snapshot lacks (an edit made offline, or the other device's concurrent edit of another contact), it publishes the
//   merged map. Publishing never deletes anything (absent ≠ restored), so a partial map is always safe to send.
// - A room whose messages can't be decrypted yet (fresh login, keys still coming from key backup / another device)
//   is retried later; nothing is overwritten meanwhile.
// - The room is created only on the first edit, after re-reading the account data from the server. If two devices
//   create one at the same time, both keep the oldest (PsstPrivateStoreRecord.winner) and the loser's names are
//   re-published into the winner, so nothing is lost.
// - Nothing is ever sent to a room that is not end-to-end encrypted or has another member (backend.state).
import Combine
import Foundation

public enum PsstPointerFetch: Sendable, Equatable {
    case content(String)
    case notSet
    case failed
}

public enum PsstPrivateRoomState: Sendable, Equatable {
    /// Joined, encrypted, only me: safe to read and write.
    case usable
    /// Not known yet (not synced to this device, encryption state unknown): wait, don't replace it.
    case unknown
    /// Left, banned, unencrypted or has other members: never write there; a new room may be created.
    case unusable
}

public enum PsstSnapshotLoad: Sendable, Equatable {
    /// Decrypted snapshot contents (event or content JSON) sent by the user.
    case loaded([String])
    /// Only undecryptable messages were found (keys not here yet).
    case undecryptable
    /// The room's timeline could not be read.
    case failed
}

/// What the sync needs from Matrix (implemented in the app by the glue, in tests by a mock).
@MainActor
public protocol PsstPrivateStoreBackend: AnyObject {
    var ownUserID: String { get }
    /// Server copy of the account data (GET …/account_data/eu.macet.psst.private_store).
    func fetchPointer() async -> PsstPointerFetch
    /// The synced local copy of the account data (nil = none).
    func localPointer() async -> String?
    func writePointer(_ contentJSON: String) async -> Bool
    /// Creates a private room, E2EE from creation, no other members; returns its ID.
    func createPrivateRoom(name: String, topic: String) async -> String?
    func state(ofRoom roomID: String) async -> PsstPrivateRoomState
    func loadSnapshots(roomID: String) async -> PsstSnapshotLoad
    func send(roomID: String, contentJSON: String) async -> Bool
    /// Starts delivering new snapshots (content or event JSON from the user) to `onSnapshot`; keep the result.
    func observe(roomID: String, onSnapshot: @escaping @MainActor (String) -> Void) -> AnyObject?
}

public enum PsstNicknameSyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case synced
    /// Saved here, not in the room yet (offline / no room yet).
    case pending
    /// The room's messages can't be decrypted on this device yet.
    case waitingForKeys
    case failed
}

@MainActor
public final class PsstNicknameSync: ObservableObject {
    @Published public private(set) var status: PsstNicknameSyncStatus = .idle

    public let store: PsstNicknameStore
    private var backend: PsstPrivateStoreBackend?
    private var record: PsstPrivateStoreRecord?
    private var observation: AnyObject?
    private var observedRoomID: String?
    private var queue: Task<Void, Never>?
    /// Everything the room is known to contain (all snapshots seen, incl. this device's own): the yardstick for
    /// "do I know something the room doesn't" — so re-delivered old snapshots never trigger a publish.
    private var remoteKnown = PsstNicknameMap.empty
    private var isPublishQueued = false
    private let clock: () -> UInt64

    public init(store: PsstNicknameStore, clock: @escaping () -> UInt64 = { UInt64(Date.now.timeIntervalSince1970 * 1000) }) {
        self.store = store
        self.clock = clock
    }

    public var roomID: String? { record?.roomID }

    /// Attaches a backend (a new session) and runs a first refresh.
    public func attach(_ backend: PsstPrivateStoreBackend) {
        self.backend = backend
        record = nil
        observation = nil
        observedRoomID = nil
        remoteKnown = .empty
        store.configure(accountID: backend.ownUserID)
        status = store.localCopy.needsPublish ? .pending : .idle
        refresh()
    }

    public func detach() {
        backend = nil
        observation = nil
        observedRoomID = nil
        record = nil
    }

    // MARK: Public operations (serialised)

    /// Re-reads the room (foreground, timer, after keys arrived) and publishes pending local edits.
    @discardableResult
    public func refresh() -> Task<Void, Never> {
        enqueue { [weak self] in await self?.performRefresh() }
    }

    /// Sets (name) or restores (nil / blank) a custom name.
    @discardableResult
    public func setNickname(_ name: String?, for userID: String) -> Task<Void, Never> {
        store.setLocal(name, for: userID, now: clock())
        status = .pending
        return enqueue { [weak self] in await self?.performPublish(create: true) }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = queue
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        queue = task
        return task
    }

    // MARK: Steps

    private func performRefresh() async {
        guard backend != nil else { return }
        if status != .pending { status = .syncing }
        guard let roomID = await resolveRoom(create: false) else {
            status = store.localCopy.needsPublish ? .pending : (status == .syncing ? .idle : status)
            return
        }
        let remote = await load(roomID)
        if store.localCopy.needsPublish || (remote != nil && store.map.hasNews(comparedTo: remoteKnown)) {
            await performPublish(create: false)
        }
    }

    /// Loads and merges the room's snapshots; returns their merged map (nil if not readable).
    private func load(_ roomID: String) async -> PsstNicknameMap? {
        guard let backend else { return nil }
        switch await backend.loadSnapshots(roomID: roomID) {
        case .loaded(let contents):
            let remote = contents.compactMap { PsstNicknameCodec.decode($0, ownUserID: backend.ownUserID) }
                .reduce(PsstNicknameMap.empty) { $0.merged(with: $1) }
            store.merge(remote)
            remoteKnown = remoteKnown.merged(with: remote)
            status = store.localCopy.needsPublish ? .pending : .synced
            return remote
        case .undecryptable:
            status = .waitingForKeys
            return nil
        case .failed:
            status = store.localCopy.needsPublish ? .pending : .failed
            return nil
        }
    }

    private func performPublish(create: Bool) async {
        guard let backend else { return }
        guard let roomID = await resolveRoom(create: create) else {
            status = .pending
            return
        }
        // A fresh device that can't read the room yet still publishes its own edits: merging is additive, the other
        // devices keep everything they know.
        let map = store.map
        if await backend.send(roomID: roomID, contentJSON: PsstNicknameCodec.messageContentJSON(map)) {
            remoteKnown = remoteKnown.merged(with: map)
            store.setNeedsPublish(false)
            if status != .waitingForKeys { status = .synced }
        } else {
            status = .pending
        }
    }

    /// Live snapshot from the room (another device edited).
    private func receive(_ json: String) {
        guard let backend, let remote = PsstNicknameCodec.decode(json, ownUserID: backend.ownUserID) else { return }
        store.merge(remote)
        remoteKnown = remoteKnown.merged(with: remote)
        if status == .waitingForKeys || status == .idle || status == .failed { status = .synced }
        // This device knows something the room doesn't (an offline edit, or the snapshot came from a device that
        // couldn't read the older ones): publish the merged map once.
        if store.map.hasNews(comparedTo: remoteKnown), !isPublishQueued {
            isPublishQueued = true
            _ = enqueue { [weak self] in
                self?.isPublishQueued = false
                await self?.performPublish(create: false)
            }
        }
    }

    // MARK: Room

    private func resolveRoom(create: Bool) async -> String? {
        guard let backend else { return nil }
        if let record, await backend.state(ofRoom: record.roomID) == .usable {
            startObserving(record.roomID)
            return record.roomID
        }

        var serverRecord: PsstPrivateStoreRecord?
        var serverKnown = true
        switch await backend.fetchPointer() {
        case .content(let json): serverRecord = PsstPrivateStoreRecord.decode(json)
        case .notSet: serverRecord = nil
        case .failed:
            serverKnown = false
            serverRecord = PsstPrivateStoreRecord.decode(await backend.localPointer())
        }

        if let serverRecord {
            switch await backend.state(ofRoom: serverRecord.roomID) {
            case .usable:
                adopt(serverRecord)
                return serverRecord.roomID
            case .unknown:
                // Not synced here yet (fresh device) — never replace a room we can't see yet.
                store.setRoomID(serverRecord.roomID)
                return nil
            case .unusable:
                break // left / not private any more: a new one may be created
            }
        }
        // Without a reliable server answer a new room could duplicate one that exists: wait.
        guard create, serverKnown else { return nil }

        guard let roomID = await backend.createPrivateRoom(name: contactsTr("contacts_store_room_name"),
                                                           topic: contactsTr("contacts_store_room_topic")) else {
            return nil
        }
        let created = PsstPrivateStoreRecord(roomID: roomID, createdTimestamp: clock())

        // Race check: another device may have written its room in the meantime — the oldest wins everywhere.
        var winner = created
        if case .content(let json) = await backend.fetchPointer(), let other = PsstPrivateStoreRecord.decode(json),
           other.roomID != roomID, await backend.state(ofRoom: other.roomID) != .unusable {
            winner = PsstPrivateStoreRecord.winner(other, created)
        }
        if winner == created {
            _ = await backend.writePointer(created.encoded())
        }
        if await backend.state(ofRoom: winner.roomID) == .usable {
            adopt(winner)
            return winner.roomID
        }
        store.setRoomID(winner.roomID)
        return nil
    }

    private func adopt(_ record: PsstPrivateStoreRecord) {
        if self.record?.roomID != record.roomID { remoteKnown = .empty }
        self.record = record
        store.setRoomID(record.roomID)
        startObserving(record.roomID)
    }

    private func startObserving(_ roomID: String) {
        guard observedRoomID != roomID, let backend else { return }
        observedRoomID = roomID
        observation = backend.observe(roomID: roomID) { [weak self] json in self?.receive(json) }
    }
}
