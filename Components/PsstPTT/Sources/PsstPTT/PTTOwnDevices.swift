// PSST (R-2701-IOS B): the own account's devices that no longer let encrypted messages out (the SDK's
// VerifiedUserHasUnsignedDevice): which ones they are, so the walkie-talkie can name them and offer „Overiť“ /
// „Odhlásiť“ right there.
//
// Sources, all of them the user's own data on the own homeserver:
//   - `GET /_matrix/client/v3/devices` — device ID, name, last seen;
//   - `POST /_matrix/client/v3/keys/query` for the own user ID — which devices the own self-signing key signed
//     (presence of the signature only: it is not verified cryptographically here; the SDK does that when it encrypts);
//   - the device IDs in the SDK error text, e.g. `VerifiedUserHasUnsignedDevice({"@me:psst.pro": ["ABCDEFGH"]})`.
// The walkie-talkie itself never depends on this: its floor goes out unencrypted as well (see PsstPTTFloorDelivery).
import Foundation
import PsstRooms

public struct PsstPTTOwnDevice: Identifiable, Equatable, Sendable {
    public enum Trust: Equatable, Sendable {
        /// Signed by the own self-signing key.
        case verified
        /// Has encryption keys, but the own self-signing key did not sign them: blocks encrypted messages.
        case unverified
        /// Has no encryption keys (it can't read encrypted messages and doesn't block them).
        case noEncryption
        /// Not known (the keys could not be read).
        case unknown
    }

    public var id: String
    public var name: String?
    public var lastSeen: Date?
    public var trust: Trust
    public var isCurrent: Bool

    public init(id: String, name: String?, lastSeen: Date?, trust: Trust, isCurrent: Bool) {
        self.id = id
        self.name = name
        self.lastSeen = lastSeen
        self.trust = trust
        self.isCurrent = isCurrent
    }

    /// The name to show: the device's own name, else its ID.
    public var displayName: String {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return id }
        return name
    }
}

public enum PsstPTTOwnDevices {
    public struct Listed: Equatable, Sendable {
        public var id: String
        public var name: String?
        public var lastSeen: Date?
    }

    public struct Keys: Equatable, Sendable {
        /// Device IDs with uploaded device keys.
        public var withKeys: Set<String>
        /// Device IDs carrying a signature of the own self-signing key.
        public var signed: Set<String>
        /// Whether the account has a self-signing key at all (no cross-signing → nothing can be "unsigned").
        public var hasSelfSigningKey: Bool
    }

    /// `GET /devices` response → the listed devices (most recently seen first).
    public static func parseDevices(_ data: Data) -> [Listed]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let devices = object["devices"] as? [[String: Any]] else {
            return nil
        }
        return devices.compactMap { device -> Listed? in
            guard let id = device["device_id"] as? String, !id.isEmpty else { return nil }
            let lastSeen = (device["last_seen_ts"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            return Listed(id: id, name: device["display_name"] as? String, lastSeen: lastSeen)
        }
        .sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
    }

    /// `POST /keys/query` body for the own user (all devices).
    public static func keysQueryBody(userID: String) -> String {
        PsstJSON.string(["device_keys": [userID: [String]()]])
    }

    /// `POST /keys/query` response → which own devices have keys and which the self-signing key signed.
    public static func parseKeys(_ data: Data, userID: String) -> Keys? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deviceKeys = (object["device_keys"] as? [String: Any])?[userID] as? [String: Any] else {
            return nil
        }
        let selfSigning = ((object["self_signing_keys"] as? [String: Any])?[userID] as? [String: Any])?["keys"] as? [String: Any]
        let selfSigningKeyIDs = Set((selfSigning ?? [:]).keys)
        var signed = Set<String>()
        for (deviceID, value) in deviceKeys {
            let signatures = ((value as? [String: Any])?["signatures"] as? [String: Any])?[userID] as? [String: Any]
            if let signatures, !selfSigningKeyIDs.isDisjoint(with: signatures.keys) {
                signed.insert(deviceID)
            }
        }
        return Keys(withKeys: Set(deviceKeys.keys), signed: signed, hasSelfSigningKey: !selfSigningKeyIDs.isEmpty)
    }

    /// The own device IDs named in an SDK error text (`VerifiedUserHasUnsignedDevice({"@me:psst.pro": ["A", "B"]})`,
    /// quotes possibly escaped). Empty when the text names none.
    public static func unsignedDeviceIDs(inErrorText text: String, ownUserID: String) -> Set<String> {
        let plain = text.replacingOccurrences(of: "\\\"", with: "\"")
        let escapedUser = NSRegularExpression.escapedPattern(for: ownUserID)
        guard let regex = try? NSRegularExpression(pattern: "\"\(escapedUser)\"\\s*:\\s*\\[([^\\]]*)\\]") else { return [] }
        var result = Set<String>()
        let range = NSRange(plain.startIndex..., in: plain)
        for match in regex.matches(in: plain, range: range) {
            guard let listRange = Range(match.range(at: 1), in: plain) else { continue }
            let list = String(plain[listRange])
            guard let item = try? NSRegularExpression(pattern: "\"([^\"\\s]+)\"") else { continue }
            for idMatch in item.matches(in: list, range: NSRange(list.startIndex..., in: list)) {
                if let idRange = Range(idMatch.range(at: 1), in: list) {
                    result.insert(String(list[idRange]))
                }
            }
        }
        return result
    }

    /// Everything known, merged: the devices the error named count as unverified whatever the keys say. Unverified
    /// first, then the others; the current device last among equals.
    public static func merge(listed: [Listed], keys: Keys?, errorDeviceIDs: Set<String>, currentDeviceID: String?) -> [PsstPTTOwnDevice] {
        var devices = listed.map { device -> PsstPTTOwnDevice in
            let trust: PsstPTTOwnDevice.Trust
            if errorDeviceIDs.contains(device.id) {
                trust = .unverified
            } else if let keys {
                if !keys.withKeys.contains(device.id) {
                    trust = .noEncryption
                } else if keys.signed.contains(device.id) {
                    trust = .verified
                } else {
                    trust = keys.hasSelfSigningKey ? .unverified : .unknown
                }
            } else {
                trust = .unknown
            }
            return PsstPTTOwnDevice(id: device.id, name: device.name, lastSeen: device.lastSeen, trust: trust,
                                    isCurrent: device.id == currentDeviceID)
        }
        // A device the error named but the list doesn't have (e.g. the list failed to load) is still shown.
        for id in errorDeviceIDs.subtracting(listed.map(\.id)).sorted() {
            devices.append(PsstPTTOwnDevice(id: id, name: nil, lastSeen: nil, trust: .unverified, isCurrent: id == currentDeviceID))
        }
        return devices.enumerated().sorted { lhs, rhs in
            let l = (lhs.element.trust == .unverified ? 0 : 1, lhs.element.isCurrent ? 1 : 0, lhs.offset)
            let r = (rhs.element.trust == .unverified ? 0 : 1, rhs.element.isCurrent ? 1 : 0, rhs.offset)
            return l < r
        }
        .map(\.element)
    }

    /// The devices that block encrypted messages: unverified ones other than this device. Only when this device itself
    /// is signed — otherwise the own identity isn't trusted here and the SDK doesn't refuse anything.
    public static func blocking(_ devices: [PsstPTTOwnDevice], keys: Keys?, currentDeviceID: String?, errorDeviceIDs: Set<String>) -> [PsstPTTOwnDevice] {
        let unverified = devices.filter { $0.trust == .unverified && !$0.isCurrent }
        if !errorDeviceIDs.isEmpty {
            return unverified
        }
        guard let keys, let currentDeviceID, keys.signed.contains(currentDeviceID) else { return [] }
        return unverified
    }

    /// The account management URL that ends one session (MAS, MSC4191 `org.matrix.session_end`), built from the
    /// URL the SDK gives for the device: whatever action it chose (older SDKs say `org.matrix.device_delete`), the
    /// action becomes `org.matrix.session_end` and `device_id` the device.
    public static func sessionEndURL(from accountURL: URL, deviceID: String) -> URL? {
        guard var components = URLComponents(url: accountURL, resolvingAgainstBaseURL: false) else { return nil }
        var items = (components.queryItems ?? []).filter { $0.name != "action" && $0.name != "device_id" }
        items.append(URLQueryItem(name: "action", value: "org.matrix.session_end"))
        items.append(URLQueryItem(name: "device_id", value: deviceID))
        components.queryItems = items
        return components.url
    }
}
