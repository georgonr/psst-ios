// PSST (LORA-CORE): what psst keeps locally per account (spec §4 storage): linked psst contacts (cards), cards sent,
// channel links (incl. the 16-byte channel secrets), "Len LoRa" rooms and the LoRa messages. Nothing of it is posted
// to Matrix. One JSON file per account in Application Support/psstcore/<account hash>/ with iOS data protection
// (complete until first unlock) — the app container, not the Keychain (channel secrets are shared in E2EE rooms anyway
// and the radio keeps them too). Deleted with the account (logout). Never contains the BLE PIN.
import CryptoKit
import Foundation

/// A psst user whose card was accepted (userID → radio pubkey) and the DM room the card came from.
public struct PsstCoreLinkedContact: Equatable, Codable, Sendable, Identifiable {
    public var userID: String
    public var publicKeyHex: String
    public var name: String
    public var roomID: String
    /// origin_server_ts (ms) of the card: a newer card replaces an older one, never the other way round.
    public var cardTimestamp: UInt64

    public var id: String { userID }
    public var publicKey: Data { PsstCoreHex.decode(publicKeyHex) ?? Data() }
    public var prefix: Data { publicKey.prefix(PsstCoreLimits.pubKeyPrefixBytes) }

    public init(userID: String, publicKeyHex: String, name: String, roomID: String, cardTimestamp: UInt64) {
        self.userID = userID
        self.publicKeyHex = publicKeyHex
        self.name = name
        self.roomID = roomID
        self.cardTimestamp = cardTimestamp
    }
}

/// A psst room linked to a private channel (by its secret; the slot on the radio is found by the secret).
public struct PsstCoreChannelLink: Equatable, Codable, Sendable {
    public var roomID: String
    public var name: String
    public var secretHex: String
    public var timestamp: UInt64
    public var isCreatedByMe: Bool

    public var secret: Data { PsstCoreHex.decode(secretHex) ?? Data() }

    public init(roomID: String, name: String, secretHex: String, timestamp: UInt64, isCreatedByMe: Bool) {
        self.roomID = roomID
        self.name = name
        self.secretHex = secretHex
        self.timestamp = timestamp
        self.isCreatedByMe = isCreatedByMe
    }
}

/// Where a LoRa message belongs.
public enum PsstCoreConversation: Hashable, Codable, Sendable {
    /// A psst room (a DM with a linked contact or a room linked to a private channel).
    case room(String)
    /// A public / #hashtag / unlinked channel (by its secret) in the LoRa tab.
    case channel(secretHex: String)
    /// A radio that is not a psst contact (by the 6-byte pubkey prefix) in the LoRa tab.
    case contact(prefixHex: String)

    public var roomID: String? {
        if case .room(let roomID) = self { return roomID }
        return nil
    }
}

public enum PsstCoreMessageStatus: String, Codable, Sendable {
    case sending, sent, delivered, failed, received

    /// "Odosiela sa…" / "Odoslané" / "Doručené" / "Nedoručené"; nil for received messages.
    public var text: String? {
        switch self {
        case .sending: PsstCoreL10n.tr("status_sending")
        case .sent: PsstCoreL10n.tr("status_sent")
        case .delivered: PsstCoreL10n.tr("status_delivered")
        case .failed: PsstCoreL10n.tr("status_failed")
        case .received: nil
        }
    }
}

/// How an own message went out (needed to send it again).
public enum PsstCoreMessageRoute: Hashable, Codable, Sendable {
    case direct(publicKeyHex: String)
    case channel(secretHex: String)
}

public struct PsstCoreMessage: Equatable, Codable, Sendable, Identifiable {
    public var id: String
    public var conversation: PsstCoreConversation
    public var isOutgoing: Bool
    /// Radio name of the sender (own radio name for own messages).
    public var senderName: String
    /// The psst user, when known (own user ID for own messages).
    public var senderUserID: String?
    public var text: String
    public var date: Date
    public var status: PsstCoreMessageStatus
    public var snr: Double?
    public var rssi: Int?
    public var route: PsstCoreMessageRoute?
    public var expectedAck: UInt32?
    /// The timestamp sent to the radio (kept for a resend, which counts `attempt` up).
    public var radioTimestamp: UInt32
    public var attempt: UInt8

    public init(id: String = UUID().uuidString, conversation: PsstCoreConversation, isOutgoing: Bool, senderName: String,
                senderUserID: String?, text: String, date: Date, status: PsstCoreMessageStatus, snr: Double? = nil, rssi: Int? = nil,
                route: PsstCoreMessageRoute? = nil, expectedAck: UInt32? = nil, radioTimestamp: UInt32 = 0, attempt: UInt8 = 0) {
        self.id = id
        self.conversation = conversation
        self.isOutgoing = isOutgoing
        self.senderName = senderName
        self.senderUserID = senderUserID
        self.text = text
        self.date = date
        self.status = status
        self.snr = snr
        self.rssi = rssi
        self.route = route
        self.expectedAck = expectedAck
        self.radioTimestamp = radioTimestamp
        self.attempt = attempt
    }
}

/// The persisted state of one account.
public struct PsstCoreAccountState: Equatable, Codable, Sendable {
    public var contacts: [String: PsstCoreLinkedContact] = [:]
    /// roomID → pubkey (hex) of the card sent there.
    public var cardsSent: [String: String] = [:]
    /// roomID → channel link.
    public var channelLinks: [String: PsstCoreChannelLink] = [:]
    public var loraOnlyRooms: Set<String> = []
    public var messages: [PsstCoreMessage] = []

    public init() {}

    /// Messages kept per account (oldest dropped first).
    public static let maxMessages = 3000

    public func contact(roomID: String) -> PsstCoreLinkedContact? {
        contacts.values.first { $0.roomID == roomID }
    }

    public func contact(publicKeyPrefix prefix: Data) -> PsstCoreLinkedContact? {
        guard prefix.count == PsstCoreLimits.pubKeyPrefixBytes else { return nil }
        return contacts.values.sorted { $0.cardTimestamp > $1.cardTimestamp }.first { $0.prefix == prefix }
    }

    public func channelLink(secretHex: String) -> PsstCoreChannelLink? {
        channelLinks.values.sorted { $0.timestamp > $1.timestamp }.first { $0.secretHex == secretHex }
    }

    public mutating func append(_ message: PsstCoreMessage) {
        messages.append(message)
        if messages.count > Self.maxMessages { messages.removeFirst(messages.count - Self.maxMessages) }
    }

    public mutating func update(messageID: String, _ change: (inout PsstCoreMessage) -> Void) {
        guard let index = messages.lastIndex(where: { $0.id == messageID }) else { return }
        change(&messages[index])
    }

    public func messages(in conversation: PsstCoreConversation) -> [PsstCoreMessage] {
        messages.filter { $0.conversation == conversation }
    }
}

public final class PsstCoreStore: @unchecked Sendable {
    public let directory: URL
    private var url: URL { directory.appendingPathComponent("state.json") }

    /// Application Support/psstcore/<first 16 bytes of SHA-256(userID), hex>.
    public static func accountDirectory(userID: String, base: URL? = nil) -> URL {
        let root = base ?? defaultRoot
        let hash = PsstCoreHex.encode(Data(SHA256.hash(data: Data(userID.utf8))).prefix(16))
        return root.appendingPathComponent(hash, isDirectory: true)
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("psstcore", isDirectory: true)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> PsstCoreAccountState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PsstCoreAccountState.self, from: data) else { return PsstCoreAccountState() }
        return state
    }

    public func save(_ state: PsstCoreAccountState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
    }

    /// Deletes everything of the account (logout).
    public func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
