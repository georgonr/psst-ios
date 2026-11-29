// PSST (L2-F): the sync engine against a mock homeserver (two devices, fresh device without keys, races) and privacy:
// nothing but the room ID leaves the encrypted payload.
import Foundation
@testable import PsstContacts
import Testing

/// One account on a fake homeserver: account data + rooms. Shared by the "devices".
@MainActor
final class FakeServer {
    var accountData: String?
    var rooms: [String: [String]] = [:] // room → sent contents (in order)
    var encrypted: Set<String> = []
    var createdRooms: [(name: String, topic: String)] = []
    var nextRoom = 1
    /// Contents written to anything the server can read in the clear (account data, room name/topic).
    var plaintextSeen: [String] = []
}

@MainActor
final class FakeDevice: PsstPrivateStoreBackend {
    let ownUserID = "@me:psst.pro"
    let server: FakeServer
    /// Rooms this device has synced (a fresh device doesn't see a room at once).
    var knownRooms: Set<String> = []
    var canDecrypt = true
    var offline = false
    var observers: [String: (String) -> Void] = [:]
    /// Hook to simulate another device acting between our two reads of the account data.
    var afterCreate: (() -> Void)?

    init(server: FakeServer) {
        self.server = server
    }

    func fetchPointer() async -> PsstPointerFetch {
        if offline { return .failed }
        return server.accountData.map { .content($0) } ?? .notSet
    }

    func localPointer() async -> String? { server.accountData }

    func writePointer(_ contentJSON: String) async -> Bool {
        guard !offline else { return false }
        server.accountData = contentJSON
        server.plaintextSeen.append(contentJSON)
        return true
    }

    func createPrivateRoom(name: String, topic: String) async -> String? {
        guard !offline else { return nil }
        let id = "!private\(server.nextRoom):psst.pro"
        server.nextRoom += 1
        server.rooms[id] = []
        server.encrypted.insert(id)
        server.createdRooms.append((name, topic))
        server.plaintextSeen += [name, topic]
        knownRooms.insert(id)
        afterCreate?()
        return id
    }

    func state(ofRoom roomID: String) async -> PsstPrivateRoomState {
        guard knownRooms.contains(roomID) else { return .unknown }
        return server.encrypted.contains(roomID) ? .usable : .unusable
    }

    func loadSnapshots(roomID: String) async -> PsstSnapshotLoad {
        guard !offline, let contents = server.rooms[roomID] else { return .failed }
        if !canDecrypt, !contents.isEmpty { return .undecryptable }
        return .loaded(contents)
    }

    func send(roomID: String, contentJSON: String) async -> Bool {
        guard !offline, server.encrypted.contains(roomID) else { return false }
        server.rooms[roomID, default: []].append(contentJSON)
        return true
    }

    func observe(roomID: String, onSnapshot: @escaping @MainActor (String) -> Void) -> AnyObject? {
        observers[roomID] = onSnapshot
        return NSObject()
    }
}

@MainActor
func makeDevice(_ server: FakeServer) -> (PsstNicknameSync, FakeDevice) {
    var now: UInt64 = 1_000
    let sync = PsstNicknameSync(store: PsstNicknameStore(directory: nil), clock: { now += 1; return now })
    let device = FakeDevice(server: server)
    sync.attach(device)
    return (sync, device)
}

@MainActor @Suite struct SyncTests {
    @Test func firstEditCreatesAnEncryptedRoomAndPublishes() async {
        let server = FakeServer()
        let (sync, _) = makeDevice(server)
        await sync.refresh().value
        #expect(server.rooms.isEmpty) // nothing created by just looking

        await sync.setNickname("Janko", for: jan).value
        #expect(server.createdRooms.count == 1)
        let roomID = PsstPrivateStoreRecord.decode(server.accountData)?.roomID
        #expect(roomID == sync.roomID)
        #expect(server.encrypted.contains(roomID ?? ""))
        #expect(PsstNicknameCodec.decode(server.rooms[roomID ?? ""]?.last)?.nickname(for: jan) == "Janko")
        #expect(sync.status == .synced)
        #expect(!sync.store.localCopy.needsPublish)
        #expect(sync.store.isPrivateStoreRoom(roomID ?? ""))
    }

    @Test func secondDeviceReadsAndConcurrentEditsMerge() async {
        let server = FakeServer()
        let (phone, phoneDevice) = makeDevice(server)
        await phone.setNickname("Janko", for: jan).value
        let roomID = phone.roomID!

        let (tablet, tabletDevice) = makeDevice(server)
        tabletDevice.knownRooms.insert(roomID)
        await tablet.refresh().value
        #expect(tablet.store.nickname(for: jan) == "Janko")

        // Both edit different contacts at the same time, then see each other's snapshot.
        await phone.setNickname("Jano", for: jan).value
        let phoneSnapshot = server.rooms[roomID]!.last!
        tabletDevice.offline = true
        await tablet.setNickname("Evka", for: eva).value
        #expect(tablet.status == .pending)
        tabletDevice.offline = false
        tabletDevice.observers[roomID]?(phoneSnapshot) // the phone's snapshot arrives by sync
        await tablet.refresh().value

        let latest = PsstNicknameCodec.decode(server.rooms[roomID]!.last!)!
        #expect(latest.names == [jan: "Jano", eva: "Evka"])
        phoneDevice.observers[roomID]?(server.rooms[roomID]!.last!)
        await phone.refresh().value
        #expect(phone.store.map.names == tablet.store.map.names)
        // Converged: nobody has news, no ping-pong.
        let count = server.rooms[roomID]!.count
        phoneDevice.observers[roomID]?(server.rooms[roomID]!.last!)
        await phone.refresh().value
        #expect(server.rooms[roomID]!.count == count)
    }

    @Test func restoreOnOneDeviceRemovesEverywhere() async {
        let server = FakeServer()
        let (phone, _) = makeDevice(server)
        await phone.setNickname("Janko", for: jan).value
        let roomID = phone.roomID!
        let (tablet, tabletDevice) = makeDevice(server)
        tabletDevice.knownRooms.insert(roomID)
        await tablet.refresh().value
        await tablet.setNickname(nil, for: jan).value
        tabletDevice.observers[roomID] = nil
        await phone.refresh().value
        #expect(phone.store.nickname(for: jan) == nil)
    }

    @Test func freshDeviceWithoutKeysKeepsItsCopyAndRetries() async {
        let server = FakeServer()
        let (phone, _) = makeDevice(server)
        await phone.setNickname("Janko", for: jan).value
        let roomID = phone.roomID!

        let (fresh, freshDevice) = makeDevice(server)
        // 1. The room hasn't synced to this device yet: no new room is created over it.
        await fresh.setNickname("Evka", for: eva).value
        #expect(server.createdRooms.count == 1)
        #expect(fresh.status == .pending)
        #expect(fresh.store.isPrivateStoreRoom(roomID)) // hidden from the list already

        // 2. Synced, but the keys are not here yet.
        freshDevice.knownRooms.insert(roomID)
        freshDevice.canDecrypt = false
        await fresh.refresh().value
        #expect(fresh.status == .waitingForKeys)
        #expect(fresh.store.nickname(for: eva) == "Evka") // kept locally
        // Its own edit was published (additive, safe) and the phone merges it without losing Janko.
        let afterFresh = PsstNicknameCodec.decode(server.rooms[roomID]!.last!)!
        #expect(afterFresh.names == [eva: "Evka"])
        await phone.refresh().value
        #expect(phone.store.map.names == [jan: "Janko", eva: "Evka"])

        // 3. Keys arrived: the retry merges everything.
        freshDevice.canDecrypt = true
        await fresh.refresh().value
        #expect(fresh.store.map.names == [jan: "Janko", eva: "Evka"])
        #expect(fresh.status == .synced)
    }

    @Test func offlineFirstEditDoesNotCreateADuplicateRoom() async {
        let server = FakeServer()
        let (sync, device) = makeDevice(server)
        device.offline = true
        await sync.setNickname("Janko", for: jan).value
        #expect(server.createdRooms.isEmpty)
        #expect(sync.status == .pending)
        #expect(sync.store.nickname(for: jan) == "Janko")
        device.offline = false
        await sync.refresh().value // refresh doesn't create…
        #expect(server.createdRooms.isEmpty)
        await sync.setNickname("Janko", for: eva).value // …the next edit does, and publishes everything
        #expect(PsstNicknameCodec.decode(server.rooms[sync.roomID!]!.last!)?.names.count == 2)
    }

    @Test func twoDevicesCreatingAtOnceConvergeOnTheOldestRoom() async {
        let server = FakeServer()
        let (phone, phoneDevice) = makeDevice(server)
        let (tablet, tabletDevice) = makeDevice(server)
        // The tablet creates its room while the phone is between "no pointer" and its own creation.
        phoneDevice.afterCreate = {
            phoneDevice.afterCreate = nil
            // An older record written by the tablet (created_ts 1).
            let tabletRoom = "!private99:psst.pro"
            server.rooms[tabletRoom] = [PsstNicknameCodec.messageContentJSON(map([(eva, "Evka", 1)]))]
            server.encrypted.insert(tabletRoom)
            server.accountData = PsstPrivateStoreRecord(roomID: tabletRoom, createdTimestamp: 1).encoded()
            phoneDevice.knownRooms.insert(tabletRoom)
            tabletDevice.knownRooms.insert(tabletRoom)
        }
        await phone.setNickname("Janko", for: jan).value
        #expect(phone.roomID == "!private99:psst.pro")
        #expect(PsstPrivateStoreRecord.decode(server.accountData)?.roomID == "!private99:psst.pro")
        await tablet.refresh().value
        #expect(tablet.store.map.names == [jan: "Janko", eva: "Evka"])
    }

    @Test func neverWritesToAnUnencryptedRoom() async {
        let server = FakeServer()
        server.rooms["!plain:psst.pro"] = []
        server.accountData = PsstPrivateStoreRecord(roomID: "!plain:psst.pro", createdTimestamp: 1).encoded()
        let (sync, device) = makeDevice(server)
        device.knownRooms.insert("!plain:psst.pro")
        await sync.setNickname("Janko", for: jan).value
        #expect(server.rooms["!plain:psst.pro"]!.isEmpty)
        // A new encrypted room replaced it.
        #expect(sync.roomID != "!plain:psst.pro")
        #expect(server.encrypted.contains(sync.roomID ?? ""))
    }

    @Test func redeliveredOldSnapshotsDoNotRepublish() async {
        let server = FakeServer()
        let (sync, device) = makeDevice(server)
        await sync.setNickname("Janko", for: jan).value
        await sync.setNickname("Evka", for: eva).value
        let roomID = sync.roomID!
        let count = server.rooms[roomID]!.count
        // The timeline observer hands over every snapshot again on each update (oldest first).
        for _ in 0..<3 {
            for snapshot in server.rooms[roomID]! { device.observers[roomID]?(snapshot) }
        }
        await sync.refresh().value
        #expect(server.rooms[roomID]!.count == count)
        #expect(sync.store.map.names == [jan: "Janko", eva: "Evka"])
    }

    @Test func ignoresSnapshotsFromOtherSenders() async {
        let server = FakeServer()
        let (sync, device) = makeDevice(server)
        await sync.setNickname("Janko", for: jan).value
        let content = PsstNicknameCodec.messageContentJSON(map([(jan, "Evil", 9_999_999)]))
        device.observers[sync.roomID!]?(#"{"type":"m.room.message","sender":"@mallory:psst.pro","content":\#(content)}"#)
        #expect(sync.store.nickname(for: jan) == "Janko")
    }
}

@MainActor @Suite struct PrivacyTests {
    @Test func onlyTheRoomIDIsOutsideTheEncryptedPayload() async throws {
        let server = FakeServer()
        let (sync, _) = makeDevice(server)
        await sync.setNickname("Janko Hraško", for: jan).value
        await sync.setNickname("Evka", for: eva).value

        // Account data: exactly version, room_id, created_ts.
        let pointer = try #require(PsstJSON.object(server.accountData))
        #expect(Set(pointer.keys) == ["version", "room_id", "created_ts"])
        // Nothing the server reads in the clear mentions a name or a contact's Matrix ID.
        for plaintext in server.plaintextSeen {
            for secret in ["Janko", "Hraško", "Evka", jan, eva] {
                #expect(!plaintext.contains(secret), "\(secret) leaked into \(plaintext)")
            }
        }
        // The readable body of the (encrypted) message is neutral too.
        let body = try #require(PsstJSON.object(server.rooms[sync.roomID!]!.last!)?["body"] as? String)
        #expect(!body.contains("Janko") && !body.contains(jan))
        #expect(body == PsstNicknameCodec.noticeBody)
        // Everything sent went to an encrypted room.
        #expect(server.rooms.keys.allSatisfy { server.encrypted.contains($0) })
    }
}
