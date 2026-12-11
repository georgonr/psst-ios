// PSST (LORA-CORE): what the session needs from the Bluetooth transport (CoreBluetooth in PsstCoreUI, a fake in tests),
// the scan list (spec §1) and the migration from Meshtastic (spec §9).
import Foundation
import Security

public enum PsstCoreLinkState: Equatable, Sendable {
    case disconnected
    /// Connecting, discovering, subscribing (the system asks for the PIN here the first time).
    case connecting
    /// Notifications on the TX characteristic are on: frames can flow.
    case connected
}

public enum PsstCoreBluetoothState: Equatable, Sendable {
    case unknown
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported
}

public struct PsstCoreDiscoveredDevice: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var advertisedName: String
    public var rssi: Int

    public init(id: UUID, advertisedName: String, rssi: Int) {
        self.id = id
        self.advertisedName = advertisedName
        self.rssi = rssi
    }

    public static let psstCorePrefix = "psstCore-"
    public static let meshCorePrefix = "MeshCore-"

    public var isPsstCore: Bool { advertisedName.hasPrefix(Self.psstCorePrefix) }
    public var isAccepted: Bool { isPsstCore || advertisedName.hasPrefix(Self.meshCorePrefix) }

    /// The advertised name without the prefix.
    public var displayName: String {
        for prefix in [Self.psstCorePrefix, Self.meshCorePrefix] where advertisedName.hasPrefix(prefix) {
            let rest = String(advertisedName.dropFirst(prefix.count))
            return rest.isEmpty ? advertisedName : rest
        }
        return advertisedName
    }
}

public enum PsstCoreScanList {
    /// psstCore devices first, then MeshCore ones; each group in the order first seen (rows never jump).
    public static func visible(_ devices: [PsstCoreDiscoveredDevice]) -> [PsstCoreDiscoveredDevice] {
        let accepted = devices.filter(\.isAccepted)
        return accepted.filter(\.isPsstCore) + accepted.filter { !$0.isPsstCore }
    }
}

@MainActor
public protocol PsstCoreTransport: AnyObject {
    var onFrame: ((Data) -> Void)? { get set }
    var onLinkState: ((PsstCoreLinkState) -> Void)? { get set }
    var onBluetoothState: ((PsstCoreBluetoothState) -> Void)? { get set }
    /// All devices seen by the current scan, in the order first seen.
    var onDiscovered: (([PsstCoreDiscoveredDevice]) -> Void)? { get set }
    /// The peripheral to connect to (remembered identifier).
    var targetID: UUID? { get set }

    func startScan()
    func stopScan()
    func connect()
    func disconnect()
    func send(_ frame: Data)
}

// MARK: - Migration from Meshtastic

public enum PsstCoreMigration {
    public static let pendingKey = "psstcore.migration.pending"
    /// Where the Meshtastic layer (PsstLab) kept its state: Application Support/psst-lab-lora/lora-state.json.
    public static let legacyDirectoryName = "psst-lab-lora"

    /// Detects the old Meshtastic data. If a radio was paired (the persisted `lastDeviceID`), the notice is flagged
    /// pending (shown once); then all old LoRa data — cards, peers, conversations, the radio id, the X25519 key — is
    /// deleted. Returns whether the notice is pending.
    @discardableResult
    public static func run(applicationSupport: URL, defaults: UserDefaults, deleteLegacyKey: () -> Void = deleteLegacyKeychainItem) -> Bool {
        let directory = applicationSupport.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path) {
            if hadPairedRadio(stateURL: directory.appendingPathComponent("lora-state.json")) {
                defaults.set(true, forKey: pendingKey)
            }
            try? FileManager.default.removeItem(at: directory)
            deleteLegacyKey()
            psstCoreLog.info("Old Meshtastic LoRa data deleted")
        }
        return defaults.bool(forKey: pendingKey)
    }

    public static func hadPairedRadio(stateURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: stateURL),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deviceID = object["lastDeviceID"] as? String else { return false }
        return !deviceID.isEmpty
    }

    /// The old X25519 key of the psst lab LoRa encryption (Keychain, service "<bundle id>.lora").
    public static func deleteLegacyKeychainItem() {
        let service = (Bundle.main.bundleIdentifier ?? "eu.macet.psst") + ".lora"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service]
        SecItemDelete(query as CFDictionary)
    }
}
