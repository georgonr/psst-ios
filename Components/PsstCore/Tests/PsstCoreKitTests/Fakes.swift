// PSST (LORA-CORE): test doubles — a transport that records frames, a manual clock / scheduler, a Matrix bridge, and
// radio frames built byte by byte like MyMesh.cpp writes them.
import Foundation
@testable import PsstCoreKit

@MainActor
final class FakeTransport: PsstCoreTransport {
    var onFrame: ((Data) -> Void)?
    var onLinkState: ((PsstCoreLinkState) -> Void)?
    var onBluetoothState: ((PsstCoreBluetoothState) -> Void)?
    var onDiscovered: (([PsstCoreDiscoveredDevice]) -> Void)?
    var targetID: UUID?
    var sent: [Data] = []
    var connectCount = 0
    var disconnectCount = 0

    func startScan() {}
    func stopScan() {}
    func connect() { connectCount += 1; onLinkState?(.connecting) }
    func disconnect() { disconnectCount += 1; onLinkState?(.disconnected) }
    func send(_ frame: Data) { sent.append(frame) }

    /// The radio answers.
    func reply(_ frame: Data) { onFrame?(frame) }

    var lastCommand: UInt8? { sent.last?.first }
}

@MainActor
final class ManualScheduler: PsstCoreScheduling {
    private struct Item { let id: Int; let fireAt: TimeInterval; let action: @MainActor @Sendable () -> Void }
    private var items: [Item] = []
    private var nextID = 0
    private var cancelled = Set<Int>()
    private(set) var time: TimeInterval = 0

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> PsstCoreCancellable {
        nextID += 1
        let id = nextID
        items.append(Item(id: id, fireAt: time + seconds, action: action))
        let box = CancelBox(scheduler: self, id: id)
        return PsstCoreCancellable { box.cancel() }
    }

    func cancel(_ id: Int) { cancelled.insert(id) }

    func advance(by seconds: TimeInterval) {
        let target = time + seconds
        while let next = items.filter({ $0.fireAt <= target && !cancelled.contains($0.id) }).min(by: { $0.fireAt < $1.fireAt }) {
            items.removeAll { $0.id == next.id }
            time = next.fireAt
            next.action()
        }
        time = target
    }
}

/// Cancels on the main actor (PsstCoreCancellable's closure is @Sendable).
final class CancelBox: @unchecked Sendable {
    weak var scheduler: ManualScheduler?
    let id: Int
    init(scheduler: ManualScheduler, id: Int) { self.scheduler = scheduler; self.id = id }
    func cancel() { MainActor.assumeIsolated { scheduler?.cancel(id) } }
}

@MainActor
final class FakeBridge: PsstCoreMatrixBridge {
    let userID: String
    var rooms: [PsstCoreRoomInfo] = []
    var sentMessages: [(roomID: String, content: [String: Any])] = []
    var names: [String: String] = [:]

    init(userID: String) { self.userID = userID }

    func cardRooms(limit: Int) async -> [PsstCoreRoomInfo] { Array(rooms.filter(\.isOneToOneDM).prefix(limit)) }
    func roomInfo(roomID: String) async -> PsstCoreRoomInfo? { rooms.first { $0.roomID == roomID } }
    func sendMessage(contentJSON: String, roomID: String) async -> Bool {
        sentMessages.append((roomID, PsstCoreJSON.object(contentJSON) ?? [:]))
        return true
    }
    func displayName(userID: String) -> String? { names[userID] }
    func roomName(roomID: String) -> String? { rooms.first { $0.roomID == roomID }?.name }
}

/// Radio frames as MyMesh.cpp writes them.
enum RadioFrames {
    /// Concatenation without long `+` chains (they time out the type checker inside #expect).
    static func cat(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }
    static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> UInt32(8 * $0)) & 0xFF) } }
    static func field(_ string: String, size: Int) -> [UInt8] {
        let bytes = Array(string.utf8.prefix(size - 1))
        return bytes + [UInt8](repeating: 0, count: size - bytes.count)
    }

    static func key(_ seed: UInt8) -> Data { Data((0..<32).map { seed &+ UInt8($0) }) }

    static func selfInfo(key: Data, name: String = "Jano", freq: UInt32 = 869_618, bw: UInt32 = 62500, sf: UInt8 = 7, cr: UInt8 = 5) -> Data {
        var bytes: [UInt8] = [5, 1, 22, 22]
        bytes += key
        bytes += le32(0) + le32(0)        // lat, lon
        bytes += [0, 0, 0, 0]             // multi_acks, advert_loc_policy, telemetry, manual_add_contacts
        bytes += le32(freq) + le32(bw) + [sf, cr]
        bytes += Array(name.utf8)
        return Data(bytes)
    }

    static func deviceInfo(maxChannels: UInt8 = 4, repeat clientRepeat: UInt8 = 0) -> Data {
        var bytes: [UInt8] = [13, 14, 50, maxChannels]
        bytes += [0x40, 0xE2, 0x01, 0x00] // BLE PIN 123456 — must be skipped
        bytes += field("10 Dec 2026", size: 12)
        bytes += field("Heltec V2", size: 40)
        bytes += field("v1.19.0-psstcore.1", size: 20)
        bytes += [clientRepeat, 0]
        return Data(bytes)
    }

    static func contact(code: UInt8 = 3, key: Data, name: String, pathLength: UInt8 = 0xFF, lastAdvert: UInt32 = 1_700_000_000) -> Data {
        var bytes: [UInt8] = [code]
        bytes += key
        bytes += [1, 0, pathLength]
        bytes += [UInt8](repeating: 0, count: 64)
        bytes += field(name, size: 32)
        bytes += le32(lastAdvert) + le32(0) + le32(0) + le32(lastAdvert)
        return Data(bytes)
    }

    static func channelInfo(index: UInt8, name: String, secret: Data) -> Data {
        Data([18, index] + field(name, size: 32) + Array(secret))
    }

    static let ok = Data([0])
    static func err(_ code: UInt8 = 2) -> Data { Data([1, code]) }
    static let noMoreMessages = Data([10])
    static let messageWaiting = Data([0x83])
    static func battery(_ millivolts: UInt16) -> Data { Data([12, UInt8(millivolts & 0xFF), UInt8(millivolts >> 8)] + le32(10) + le32(100)) }
    static func contactsStart(_ count: UInt32) -> Data { Data([2] + le32(count)) }
    static let endOfContacts = Data([4] + le32(0))
    static func sent(ack: UInt32, timeout: UInt32 = 8000, flood: Bool = true) -> Data { Data([6, flood ? 1 : 0] + le32(ack) + le32(timeout)) }
    static func confirmed(ack: UInt32) -> Data { Data([0x82] + le32(ack) + le32(1200)) }

    static func contactMessageV3(prefix: Data, text: String, snrQuarter: Int8 = 26, timestamp: UInt32 = 1_765_400_000) -> Data {
        Data([16, UInt8(bitPattern: snrQuarter), 0, 0] + Array(prefix.prefix(6)) + [0xFF, 0] + le32(timestamp) + Array(text.utf8))
    }

    static func channelMessageV3(index: UInt8, text: String, snrQuarter: Int8 = -8, timestamp: UInt32 = 1_765_400_000) -> Data {
        Data([17, UInt8(bitPattern: snrQuarter), 0, 0, index, 2, 0] + le32(timestamp) + Array(text.utf8))
    }
}
