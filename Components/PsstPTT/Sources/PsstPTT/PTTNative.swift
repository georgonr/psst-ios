// PSST (R-2701-IOS2 B): the walkie-talkie without a web layer — the pure logic behind the app's native media session
// (Element's MatrixRTC core with its native LiveKit stack, the `ElementCall` package the app already ships), so it is
// tested with `swift test`:
//   PsstPTTEngine              the Element Call web view (default since WALKIE-FIX 27.01.0) or the native core
//   PsstPTTJoinedWalkie(Store) the walkie-talkie joined on this device, kept across app termination and reboots
//   PsstPTTChannelPolicy       when a push-to-talk system channel without a connected walkie-talkie may be left
//   PsstPTTReconnectBackoff    how long to wait before the media connection is tried again
//   PsstPTTRecordingGate       when the native recorder of an own transmission starts and stops
//   PsstPTTNativeStats         what the native media session reports for „Diagnostika“ (levels, keys, encryption)
import Foundation

// MARK: - Engine

/// Which media layer a walkie-talkie uses. Read when it connects, so a change applies to the next connect.
public enum PsstPTTEngine: String, Sendable, CaseIterable {
    /// The MatrixRTC core and its native LiveKit stack (no web view). PSST (WALKIE-FIX 27.01.0): experimental — on
    /// 27.01.0 (17) it never asked for its LiveKit token (the bindings lack it) and rejoined the call every few seconds;
    /// only chosen explicitly in the walkie-talkie settings.
    case native
    /// The hidden Element Call web view (the R-2701 path). PSST (WALKIE-FIX 27.01.0): the default again — the path that
    /// gets its token and connects (server logs 11. 12. 2026).
    case web

    public static let defaultsKey = "psst.ptt.engine"

    /// PSST (WALKIE-FIX 27.01.0): set once the engine stored by 27.01.0 (17)/(18) was reset to the default.
    public static let migrationKey = "psst.ptt.engine.walkieFix2701"

    public static func current(_ defaults: UserDefaults = .standard) -> PsstPTTEngine {
        if !defaults.bool(forKey: migrationKey) {
            // A „native“ stored before this fix came from the old default, not from a choice in the new settings.
            defaults.removeObject(forKey: defaultsKey)
            defaults.set(true, forKey: migrationKey)
        }
        guard let raw = defaults.string(forKey: defaultsKey), let engine = PsstPTTEngine(rawValue: raw) else {
            return .web
        }
        return engine
    }

    public static func set(_ engine: PsstPTTEngine, _ defaults: UserDefaults = .standard) {
        defaults.set(engine.rawValue, forKey: defaultsKey)
    }
}

// MARK: - The joined walkie-talkie

/// The walkie-talkie the user connected on this device. It stays joined until „Odpojiť“ (or the system UI's leave):
/// backgrounding, locking, the app being killed or the phone rebooting never disconnect it.
public struct PsstPTTJoinedWalkie: Codable, Equatable, Sendable {
    public var userID: String
    public var pttRoomID: String
    public var parentRoomID: String
    public var parentName: String
    public var joinedAt: Date

    public init(userID: String, pttRoomID: String, parentRoomID: String, parentName: String, joinedAt: Date) {
        self.userID = userID
        self.pttRoomID = pttRoomID
        self.parentRoomID = parentRoomID
        self.parentName = parentName
        self.joinedAt = joinedAt
    }
}

public enum PsstPTTJoinedWalkieStore {
    public static let defaultsKey = "psst.ptt.joinedWalkie"

    public static func encode(_ walkie: PsstPTTJoinedWalkie) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(walkie)
    }

    public static func decode(_ data: Data?) -> PsstPTTJoinedWalkie? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let walkie = try? decoder.decode(PsstPTTJoinedWalkie.self, from: data),
              !walkie.userID.isEmpty, !walkie.pttRoomID.isEmpty, !walkie.parentRoomID.isEmpty else {
            return nil
        }
        return walkie
    }

    /// The joined walkie-talkie of this account (another account's is never restored).
    public static func load(userID: String, _ defaults: UserDefaults = .standard) -> PsstPTTJoinedWalkie? {
        guard let walkie = decode(defaults.data(forKey: defaultsKey)), walkie.userID == userID else { return nil }
        return walkie
    }

    public static func save(_ walkie: PsstPTTJoinedWalkie, _ defaults: UserDefaults = .standard) {
        guard let data = encode(walkie) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    public static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

// MARK: - The system channel

public enum PsstPTTChannelPolicy {
    public enum Reason: String, Sendable {
        /// CallKit accepted an incoming call (it only rings).
        case incomingCall
        /// A call of this account started (answered or placed).
        case callStarted
        /// „Odpojiť“ while no walkie-talkie object exists.
        case disconnect
        /// The PTT room behind the channel is gone (not joined any more).
        case roomGone
    }

    /// Whether a joined system channel that has no walkie-talkie object behind it right now is left. A channel of the
    /// joined walkie-talkie (``PsstPTTJoinedWalkie``) or of one being reconnected is kept for a ringing call — the
    /// walkie-talkie behind it is being re-created; only a real call, „Odpojiť“ or a vanished room leave it.
    public static func shouldLeave(joinedRoomID: String?, activeRoomID: String?, joinedWalkieRoomID: String?,
                                   reconnectingRoomIDs: Set<String>, reason: Reason) -> Bool {
        guard let joinedRoomID, activeRoomID == nil else { return false }
        switch reason {
        case .callStarted, .disconnect, .roomGone:
            return true
        case .incomingCall:
            return joinedRoomID != joinedWalkieRoomID && !reconnectingRoomIDs.contains(joinedRoomID)
        }
    }
}

// MARK: - Reconnecting the media

/// The media connection of a joined walkie-talkie is tried again after a loss (the app was suspended, the network
/// changed, the core gave up on the SFU), sooner at first, then every 30 s. A wake push, the app coming to the
/// foreground or a transmission tries at once (``reset()``).
public struct PsstPTTReconnectBackoff: Equatable, Sendable {
    public static let delays: [Double] = [1, 2, 5, 10, 20, 30]

    public private(set) var attempt = 0

    public init() { }

    public mutating func nextDelay() -> Double {
        let delay = Self.delays[min(attempt, Self.delays.count - 1)]
        attempt += 1
        return delay
    }

    public mutating func reset() {
        attempt = 0
    }
}

// MARK: - Recording an own transmission

/// The native recorder of an own transmission runs while this device transmits and the audio session is active (the
/// PushToTalk framework activates it — the app never does): it starts with whichever of the two comes second and
/// ends with the transmission (or when the system takes the audio session away). Every transmission is kept.
public struct PsstPTTRecordingGate: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case start(id: Int)
        case finish(id: Int)
    }

    public private(set) var transmissionID: Int?
    public private(set) var isAudioActive: Bool
    public private(set) var recordingID: Int?
    /// The transmission whose recording already ended (a second activation in it doesn't start another file).
    private var finishedID: Int?

    public init(isAudioActive: Bool = false) {
        self.isAudioActive = isAudioActive
    }

    public var isRecording: Bool {
        recordingID != nil
    }

    public mutating func transmissionBegan(id: Int) -> [Effect] {
        var effects = transmissionEnded()
        transmissionID = id
        effects += startIfReady()
        return effects
    }

    public mutating func transmissionEnded() -> [Effect] {
        transmissionID = nil
        return finish()
    }

    public mutating func audioSessionChanged(isActive: Bool) -> [Effect] {
        isAudioActive = isActive
        return isActive ? startIfReady() : finish()
    }

    private mutating func startIfReady() -> [Effect] {
        guard let transmissionID, isAudioActive, recordingID == nil, finishedID != transmissionID else { return [] }
        recordingID = transmissionID
        return [.start(id: transmissionID)]
    }

    private mutating func finish() -> [Effect] {
        guard let recordingID else { return [] }
        self.recordingID = nil
        finishedID = recordingID
        return [.finish(id: recordingID)]
    }
}

public extension PsstWalkieRecording {
    /// The length of a recording from its decoded samples — the real audio, never the wall clock and never a
    /// container header (a fragmented MP4 from MediaRecorder may carry none). More than 0 for any audio at all.
    static func duration(sampleCount: Int, sampleRate: Double) -> TimeInterval {
        guard sampleCount > 0, sampleRate > 0 else { return 0 }
        return max(Double(sampleCount) / sampleRate, 0.001)
    }

    /// Whole milliseconds as Matrix carries them (`info.duration`, the MSC1767 audio duration), rounded up so that a
    /// recording of any length never reads 0.
    static func milliseconds(_ duration: TimeInterval) -> UInt64 {
        guard duration > 0 else { return 0 }
        return max(1, UInt64((duration * 1000).rounded(.up)))
    }
}

// MARK: - Native media statistics

/// What the native media session reports, every second, for „Diagnostika“ and the per-talk log line.
public struct PsstPTTNativeStats: Equatable, Sendable {
    public var time: Date
    /// The core's call status (connecting / connected / ended …).
    public var status: String
    /// Our own SFU connection (interruptions.ownMedia).
    public var ownMedia: String
    /// Whether the homeserver answers the core.
    public var signalling: String
    /// The call's members (membership projection), ourselves included.
    public var members: Int
    /// Remote members we play (tiles).
    public var remoteMembers: Int
    public var outboundLevel: Double?
    public var inboundLevel: Double?
    public var isMicrophoneMuted: Bool
    public var isMicrophonePublished: Bool
    /// The call's audio engine was started after the system activated the audio session (and not stopped since).
    public var isAudioStarted: Bool
    public var membersMissingKeys: [String]
    /// Member ID → frame encryption state (ok / missingKey / decryptionFailed / encryptionFailed / internalError).
    public var frameEncryption: [String: String]
    public var bytesReceived: UInt64?
    public var packetsReceived: UInt64?
    public var packetsLost: Int64?
    public var concealedFraction: Double?
    public var keysImported: Int
    public var reconnects: Int
    public var lastError: String?

    public init(time: Date, status: String = "?", ownMedia: String = "?", signalling: String = "?", members: Int = 0,
                remoteMembers: Int = 0, outboundLevel: Double? = nil, inboundLevel: Double? = nil, isMicrophoneMuted: Bool = true,
                isMicrophonePublished: Bool = false, isAudioStarted: Bool = false, membersMissingKeys: [String] = [],
                frameEncryption: [String: String] = [:], bytesReceived: UInt64? = nil, packetsReceived: UInt64? = nil,
                packetsLost: Int64? = nil, concealedFraction: Double? = nil, keysImported: Int = 0, reconnects: Int = 0,
                lastError: String? = nil) {
        self.time = time
        self.status = status
        self.ownMedia = ownMedia
        self.signalling = signalling
        self.members = members
        self.remoteMembers = remoteMembers
        self.outboundLevel = outboundLevel
        self.inboundLevel = inboundLevel
        self.isMicrophoneMuted = isMicrophoneMuted
        self.isMicrophonePublished = isMicrophonePublished
        self.isAudioStarted = isAudioStarted
        self.membersMissingKeys = membersMissingKeys
        self.frameEncryption = frameEncryption
        self.bytesReceived = bytesReceived
        self.packetsReceived = packetsReceived
        self.packetsLost = packetsLost
        self.concealedFraction = concealedFraction
        self.keysImported = keysImported
        self.reconnects = reconnects
        self.lastError = lastError
    }

    /// The level sent is the local member's meter; the level received is the loudest remote member's.
    public static func levels(_ levels: [String: Float], localMemberID: String) -> (outbound: Double?, inbound: Double?) {
        let outbound = levels[localMemberID].map { Double($0) }
        let remote = levels.filter { $0.key != localMemberID }.map { Double($0.value) }
        return (outbound, remote.max())
    }

    /// How many members' frames decrypt (`ok`) of all with a reported state.
    public var decryptingMembers: (ok: Int, total: Int) {
        (frameEncryption.values.filter { $0 == "ok" }.count, frameEncryption.count)
    }
}

public extension PsstPTTTransmissionSummary {
    /// The native engine's line per transmission / received talk.
    static func nativeLine(sending: Bool, duration: TimeInterval, maxLevel: Double?, stats: PsstPTTNativeStats?) -> String {
        let level = maxLevel.map { String(format: "%.3f", $0) } ?? "–"
        guard let stats else {
            return "PSST PTT: \(sending ? "sent" : "received") \(String(format: "%.1f", duration)) s, max level \(level), no native stats"
        }
        let keys = stats.membersMissingKeys.isEmpty ? "keys ok" : "missing keys \(stats.membersMissingKeys.count)"
        let decrypting = stats.decryptingMembers
        return "PSST PTT: \(sending ? "sent" : "received") \(String(format: "%.1f", duration)) s, max level \(level), "
            + "status \(stats.status), media \(stats.ownMedia), members \(stats.members), mic muted=\(stats.isMicrophoneMuted), "
            + "audio started=\(stats.isAudioStarted), \(keys), decrypting \(decrypting.ok)/\(decrypting.total)"
    }
}
