// PSST (LORA-CORE): the Matrix events that link psst users and rooms to LoRa (spec §3, §5) — exactly the same JSON
// on Android. Both are `m.room.message` / `m.notice` in encrypted rooms; other clients see the body.
import Foundation

/// `eu.macet.psst.meshcore_card`: the radio public key of the sender, sent automatically into encrypted DMs.
public struct PsstCoreCard: Equatable, Sendable, Codable {
    public static let key = "eu.macet.psst.meshcore_card"
    public static let body = "📡 psst LoRa (psstCore)"
    public static let version = 1

    public var publicKeyHex: String
    public var name: String
    public var userID: String

    public init(publicKeyHex: String, name: String, userID: String) {
        self.publicKeyHex = publicKeyHex
        self.name = name
        self.userID = userID
    }

    public var publicKey: Data { PsstCoreHex.decode(publicKeyHex) ?? Data() }

    /// The content of the m.room.message event.
    public var content: [String: Any] {
        ["msgtype": "m.notice",
         "body": Self.body,
         Self.key: ["v": Self.version, "pubkey": publicKeyHex, "name": name, "user_id": userID] as [String: Any]]
    }

    /// The card inside an event content; nil when missing or malformed (the pubkey must be 64 lowercase hex).
    public static func parse(content: [String: Any]) -> PsstCoreCard? {
        guard let card = content[key] as? [String: Any],
              let pubkey = card["pubkey"] as? String, PsstCoreHex.isLowercaseHex(pubkey, bytes: PsstCoreLimits.publicKeyBytes),
              let userID = card["user_id"] as? String, !userID.isEmpty else { return nil }
        let name = (card["name"] as? String) ?? ""
        return PsstCoreCard(publicKeyHex: pubkey, name: name, userID: userID)
    }
}

/// `eu.macet.psst.meshcore_channel`: a private channel shared into a room.
public struct PsstCoreChannelShare: Equatable, Sendable, Codable {
    public static let key = "eu.macet.psst.meshcore_channel"
    public static let bodyPrefix = "📡 psst LoRa kanál / channel: "
    public static let version = 1

    public var name: String
    public var secretHex: String

    public init(name: String, secretHex: String) {
        self.name = name
        self.secretHex = secretHex
    }

    public var secret: Data { PsstCoreHex.decode(secretHex) ?? Data() }

    public var content: [String: Any] {
        ["msgtype": "m.notice",
         "body": Self.bodyPrefix + name,
         Self.key: ["v": Self.version, "name": name, "secret": secretHex] as [String: Any]]
    }

    /// The channel inside an event content; nil when missing or malformed (the secret must be 32 lowercase hex).
    public static func parse(content: [String: Any]) -> PsstCoreChannelShare? {
        guard let channel = content[key] as? [String: Any],
              let secret = channel["secret"] as? String, PsstCoreHex.isLowercaseHex(secret, bytes: PsstCoreLimits.channelSecretBytes),
              let name = channel["name"] as? String, !name.isEmpty else { return nil }
        return PsstCoreChannelShare(name: PsstCoreText.truncateUTF8(name, maxBytes: PsstCoreLimits.maxNameBytes), secretHex: secret)
    }
}

/// What a psst event in a timeline is, for the compact line shown instead of the bubble.
public enum PsstCoreTimelineEvent: Equatable, Sendable {
    case card(PsstCoreCard)
    case channel(PsstCoreChannelShare)

    /// Cheap check of the body first (the timeline factory runs for every message).
    public static func mayBePsstCore(body: String) -> Bool {
        body.hasPrefix("📡 psst LoRa")
    }

    /// Parses the full event JSON (as the SDK keeps it) of a notice whose body passed ``mayBePsstCore(body:)``.
    public static func parse(eventJSON: String?) -> PsstCoreTimelineEvent? {
        guard let event = PsstCoreJSON.object(eventJSON), let content = event["content"] as? [String: Any] else { return nil }
        return parse(content: content)
    }

    public static func parse(content: [String: Any]) -> PsstCoreTimelineEvent? {
        if let card = PsstCoreCard.parse(content: content) { return .card(card) }
        if let channel = PsstCoreChannelShare.parse(content: content) { return .channel(channel) }
        return nil
    }

    /// "📡 LoRa kontakt prepojený" / "📡 LoRa kanál pripojený: <name>".
    public var timelineText: String {
        switch self {
        case .card: PsstCoreL10n.tr("contact_linked")
        case .channel(let channel): PsstCoreL10n.tr("channel_linked", channel.name)
        }
    }
}

/// An event as seen by the app: where it is, who sent it, when.
public struct PsstCoreEventContext: Equatable, Sendable {
    public var roomID: String
    public var isRoomEncrypted: Bool
    public var senderID: String
    public var ownUserID: String
    /// origin_server_ts in milliseconds.
    public var timestamp: UInt64

    public init(roomID: String, isRoomEncrypted: Bool, senderID: String, ownUserID: String, timestamp: UInt64) {
        self.roomID = roomID
        self.isRoomEncrypted = isRoomEncrypted
        self.senderID = senderID
        self.ownUserID = ownUserID
        self.timestamp = timestamp
    }
}

public enum PsstCoreAcceptance {
    /// Spec §3: room encrypted, sender == card.user_id, sender != me, pubkey is 64 hex (parse), newest wins.
    public static func acceptsCard(_ card: PsstCoreCard, context: PsstCoreEventContext, existing: PsstCoreLinkedContact?) -> Bool {
        guard context.isRoomEncrypted, context.senderID == card.userID, context.senderID != context.ownUserID,
              PsstCoreHex.isLowercaseHex(card.publicKeyHex, bytes: PsstCoreLimits.publicKeyBytes) else { return false }
        if let existing, existing.cardTimestamp >= context.timestamp { return false }
        return true
    }

    /// Spec §5: only in encrypted rooms, sender != me, newest per room wins.
    public static func acceptsChannel(_ channel: PsstCoreChannelShare, context: PsstCoreEventContext, existing: PsstCoreChannelLink?) -> Bool {
        guard context.isRoomEncrypted, context.senderID != context.ownUserID,
              PsstCoreHex.isLowercaseHex(channel.secretHex, bytes: PsstCoreLimits.channelSecretBytes) else { return false }
        if let existing, existing.timestamp >= context.timestamp, existing.secretHex != channel.secretHex { return false }
        if let existing, existing.secretHex == channel.secretHex { return false } // nothing new
        return true
    }
}

public enum PsstCoreJSON {
    public static func object(_ json: String?) -> [String: Any]? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Compact JSON with sorted keys (same bytes for the same content on every run).
    public static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
