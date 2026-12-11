// PSST (R-2701-IOS A): the hidden „Diagnostika“ of a connected walkie-talkie — what the page reports every second
// (``PsstPTTPageScript``) and what the app knows (microphone permission, WebKit capture state, PushToTalk audio
// session, route, floor channels), as sections for the screen and as plain text to copy.
//
// What it can and cannot show about E2EE (stated on the screen too): it counts the encoded transforms LiveKit put on
// the senders / receivers (encryption is on the media path), and the Element Call log lines about media keys it
// received ("Sent new key to livekit", one per participant and key index) and about encryption errors. It cannot show
// the keys themselves or prove that both sides hold the same key; received packets with a level of 0 and many
// concealed samples while somebody talks are the sign of undecryptable audio.
import Foundation

// MARK: - The page's report

public struct PsstPTTPageStats: Equatable, Sendable {
    public struct PeerConnection: Equatable, Sendable {
        public var state: String
        public var ice: String
        public var audioSenders: Int
        public var encryptedSenders: Int
        public var audioReceivers: Int
        public var decryptingReceivers: Int
        public var roundTripTime: Double?
    }

    public struct Inbound: Equatable, Sendable {
        public var id: String
        public var level: Double?
        public var bytes: Double?
        public var packets: Double?
        public var lost: Double?
        public var concealed: Double?
        public var samples: Double?
    }

    public struct MicTrack: Equatable, Sendable {
        public var state: String
        public var muted: Bool
        public var enabled: Bool
    }

    public struct AudioElement: Equatable, Sendable {
        public var paused: Bool
        public var muted: Bool
        public var tracks: Int
        public var liveTracks: Int
    }

    public var time: Date
    public var visibility: String
    public var peerConnections: [PeerConnection]
    /// The microphone level (media-source), 0…1.
    public var outboundLevel: Double?
    public var bytesSent: Double?
    public var packetsSent: Double?
    public var inbound: [Inbound]
    public var micTracks: [MicTrack]
    public var audioElements: [AudioElement]
    public var audioContexts: [String]
    public var encodeTransforms: Int
    public var decodeTransforms: Int
    public var keyLogLines: Int
    public var keyParticipants: Int
    public var encryptionErrors: Int
    public var lastEncryptionError: String?
    public var getUserMediaCalls: Int
    public var getUserMediaErrors: Int
    public var lastGetUserMediaError: String?
    public var recording: String

    public init?(json: String) {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        func double(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
        func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }
        func bool(_ value: Any?) -> Bool { (value as? NSNumber)?.boolValue ?? false }
        func list(_ key: String) -> [[String: Any]] { object[key] as? [[String: Any]] ?? [] }

        time = Date(timeIntervalSince1970: (double(object["t"]) ?? 0) / 1000)
        visibility = object["visibility"] as? String ?? "?"
        peerConnections = list("pcs").map {
            PeerConnection(state: $0["state"] as? String ?? "?", ice: $0["ice"] as? String ?? "?",
                           audioSenders: int($0["senders"]), encryptedSenders: int($0["encSenders"]),
                           audioReceivers: int($0["receivers"]), decryptingReceivers: int($0["decReceivers"]),
                           roundTripTime: double($0["rtt"]))
        }
        let out = list("out")
        let levels = out.compactMap { $0["source"] != nil ? double($0["level"]) : nil }
        outboundLevel = levels.max()
        let sentBytes = out.compactMap { double($0["bytes"]) }
        let sentPackets = out.compactMap { double($0["packets"]) }
        bytesSent = sentBytes.isEmpty ? nil : sentBytes.reduce(0, +)
        packetsSent = sentPackets.isEmpty ? nil : sentPackets.reduce(0, +)
        inbound = list("inb").map {
            Inbound(id: $0["id"] as? String ?? "", level: double($0["level"]), bytes: double($0["bytes"]),
                    packets: double($0["packets"]), lost: double($0["lost"]), concealed: double($0["concealed"]),
                    samples: double($0["samples"]))
        }
        micTracks = list("mic").map { MicTrack(state: $0["state"] as? String ?? "?", muted: bool($0["muted"]), enabled: bool($0["enabled"])) }
        audioElements = list("audioElements").map {
            AudioElement(paused: bool($0["paused"]), muted: bool($0["muted"]), tracks: int($0["tracks"]), liveTracks: int($0["live"]))
        }
        audioContexts = object["contexts"] as? [String] ?? []
        let e2ee = object["e2ee"] as? [String: Any] ?? [:]
        encodeTransforms = int(e2ee["encode"])
        decodeTransforms = int(e2ee["decode"])
        keyLogLines = int(e2ee["keyLogs"])
        keyParticipants = int(e2ee["keyParticipants"])
        encryptionErrors = int(e2ee["errors"])
        lastEncryptionError = e2ee["lastError"] as? String
        let gum = object["gum"] as? [String: Any] ?? [:]
        getUserMediaCalls = int(gum["calls"])
        getUserMediaErrors = int(gum["errors"])
        lastGetUserMediaError = gum["lastError"] as? String
        recording = object["recording"] as? String ?? "?"
    }

    /// The live microphone track, if any (the last one Element Call got).
    public var liveMicTrack: MicTrack? {
        micTracks.last { $0.state == "live" }
    }

    public var totalBytesReceived: Double? {
        let values = inbound.compactMap(\.bytes)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    public var totalPacketsReceived: Double? {
        let values = inbound.compactMap(\.packets)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    public var inboundLevel: Double? {
        inbound.compactMap(\.level).max()
    }
}

// MARK: - What the app knows

public struct PsstPTTNativeDiagnostics: Equatable, Sendable {
    public enum Permission: String, Sendable {
        case granted
        case denied
        case undetermined
        case unknown
    }

    public struct AudioSessionEvent: Equatable, Sendable {
        public var activated: Bool
        public var date: Date

        public init(activated: Bool, date: Date) {
            self.activated = activated
            self.date = date
        }
    }

    public var microphonePermission: Permission = .unknown
    /// WKWebView.microphoneCaptureState: none / active / muted.
    public var webCaptureState: String = "?"
    /// How often the app set the capture back to active (it was muted while transmitting).
    public var captureReactivations = 0
    public var usesSystemChannel = false
    /// The latest PushToTalk audio session activations / deactivations (newest last).
    public var audioSessionEvents: [AudioSessionEvent] = []
    /// The current route's outputs / inputs (port types).
    public var outputs: [String] = []
    public var inputs: [String] = []
    public var speakerOverrides = 0
    public var appState: String = "?"
    public var connection: String = "?"
    public var floor: String = "?"
    /// Floor events sent / failed on the unencrypted and encrypted channels.
    public var plainSent = 0
    public var plainFailed = 0
    public var encryptedSent = 0
    public var encryptedFailed = 0
    public var lastFloorError: String?
    public var recordingsSent = 0
    public var recordingsDiscarded = 0
    public var lastRecordingError: String?
    /// PSST (R-2701-IOS2 B): the media engine (native / web) and the native recorder's state.
    public var engine: String = "web"
    public var nativeRecorder: String?

    public init() { }

    public mutating func noteAudioSession(activated: Bool, at date: Date) {
        audioSessionEvents.append(AudioSessionEvent(activated: activated, date: date))
        if audioSessionEvents.count > 6 {
            audioSessionEvents.removeFirst(audioSessionEvents.count - 6)
        }
    }
}

// MARK: - The report

public struct PsstPTTDiagnosticsReport: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var label: String
        public var value: String
        public var id: String { label }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public var title: String
        public var rows: [Row]
        public var id: String { title }
    }

    public var sections: [Section]
    public var generatedAt: Date

    /// - Parameters:
    ///   - current / previous: the page's last two reports (the rates are computed between them).
    public init(native: PsstPTTNativeDiagnostics, current: PsstPTTPageStats?, previous: PsstPTTPageStats?, now: Date,
                nativeStats: PsstPTTNativeStats? = nil) {
        generatedAt = now
        if let nativeStats {
            sections = Self.nativeSections(native: native, stats: nativeStats, now: now)
            return
        }
        var sections: [Section] = []

        var microphone: [Row] = [
            Row(label: "Mic permission", value: native.microphonePermission.rawValue),
            Row(label: "WebKit capture", value: native.webCaptureState),
            Row(label: "Capture re-activated", value: "\(native.captureReactivations)×")
        ]
        if let current {
            if let track = current.liveMicTrack {
                microphone.append(Row(label: "Mic track", value: "\(track.state), muted=\(track.muted), enabled=\(track.enabled)"))
            } else {
                microphone.append(Row(label: "Mic track", value: current.micTracks.isEmpty ? "none yet" : "ended (\(current.micTracks.count))"))
            }
            microphone.append(Row(label: "getUserMedia", value: "\(current.getUserMediaCalls)× (errors \(current.getUserMediaErrors)\(current.lastGetUserMediaError.map { ": \($0)" } ?? ""))"))
        }
        sections.append(Section(title: "Microphone", rows: microphone))

        var session: [Row] = [
            Row(label: "PushToTalk channel", value: native.usesSystemChannel ? "yes" : "no"),
            Row(label: "Output", value: native.outputs.isEmpty ? "?" : native.outputs.joined(separator: ", ")),
            Row(label: "Input", value: native.inputs.isEmpty ? "?" : native.inputs.joined(separator: ", ")),
            Row(label: "Speaker override", value: "\(native.speakerOverrides)×"),
            Row(label: "App state", value: native.appState)
        ]
        if native.audioSessionEvents.isEmpty {
            session.append(Row(label: "Audio session", value: "no didActivate / didDeactivate yet"))
        }
        for (index, event) in native.audioSessionEvents.reversed().enumerated() {
            session.append(Row(label: index == 0 ? "Audio session" : "Audio session −\(index)",
                               value: "\(event.activated ? "didActivate" : "didDeactivate") \(Self.time(event.date)) (\(Self.ago(event.date, now: now)) ago)"))
        }
        sections.append(Section(title: "Audio session", rows: session))

        var levels: [Row] = []
        if let current {
            let interval = previous.map { current.time.timeIntervalSince($0.time) } ?? 0
            levels.append(Row(label: "Level sent", value: Self.level(current.outboundLevel)))
            levels.append(Row(label: "Sent", value: "\(Self.bytes(current.bytesSent)), \(Self.count(current.packetsSent)) packets\(Self.rate(current.bytesSent, previous?.bytesSent, interval))"))
            levels.append(Row(label: "Level received", value: Self.level(current.inboundLevel)))
            levels.append(Row(label: "Received", value: "\(Self.bytes(current.totalBytesReceived)), \(Self.count(current.totalPacketsReceived)) packets\(Self.rate(current.totalBytesReceived, previous?.totalBytesReceived, interval))"))
            for (index, stream) in current.inbound.enumerated() {
                let lost = stream.lost.map { ", lost \(Int($0))" } ?? ""
                let concealed = (stream.concealed != nil && stream.samples != nil)
                    ? ", concealed \(Int(stream.concealed ?? 0))/\(Int(stream.samples ?? 0))" : ""
                levels.append(Row(label: "Stream \(index + 1)", value: "level \(Self.level(stream.level)), \(Self.bytes(stream.bytes))\(lost)\(concealed)"))
            }
            let elements = current.audioElements
            levels.append(Row(label: "<audio> elements", value: elements.isEmpty ? "none"
                    : "\(elements.count) (paused \(elements.filter(\.paused).count), live tracks \(elements.map(\.liveTracks).reduce(0, +)))"))
            levels.append(Row(label: "AudioContext", value: current.audioContexts.isEmpty ? "none" : current.audioContexts.joined(separator: ", ")))
            levels.append(Row(label: "Page", value: current.visibility))
        } else {
            levels.append(Row(label: "Page", value: "no data yet"))
        }
        sections.append(Section(title: "Audio", rows: levels))

        var connection: [Row] = [
            Row(label: "Walkie-talkie", value: native.connection),
            Row(label: "Floor", value: native.floor)
        ]
        if let current {
            if current.peerConnections.isEmpty {
                connection.append(Row(label: "LiveKit", value: "no peer connection"))
            }
            for (index, pc) in current.peerConnections.enumerated() {
                let rtt = pc.roundTripTime.map { String(format: ", RTT %.0f ms", $0 * 1000) } ?? ""
                connection.append(Row(label: "Peer connection \(index + 1)", value: "\(pc.state), ICE \(pc.ice)\(rtt)"))
            }
        }
        connection.append(Row(label: "Floor unencrypted", value: "sent \(native.plainSent), failed \(native.plainFailed)"))
        connection.append(Row(label: "Floor encrypted", value: "sent \(native.encryptedSent), failed \(native.encryptedFailed)"))
        if let error = native.lastFloorError {
            connection.append(Row(label: "Last floor error", value: error))
        }
        sections.append(Section(title: "Connection", rows: connection))

        var e2ee: [Row] = []
        if let current {
            let senders = current.peerConnections.reduce(0) { $0 + $1.audioSenders }
            let encryptedSenders = current.peerConnections.reduce(0) { $0 + $1.encryptedSenders }
            let receivers = current.peerConnections.reduce(0) { $0 + $1.audioReceivers }
            let decrypting = current.peerConnections.reduce(0) { $0 + $1.decryptingReceivers }
            e2ee.append(Row(label: "Encrypting senders", value: "\(encryptedSenders)/\(senders) (transforms \(current.encodeTransforms))"))
            e2ee.append(Row(label: "Decrypting receivers", value: "\(decrypting)/\(receivers) (transforms \(current.decodeTransforms))"))
            e2ee.append(Row(label: "Media keys (participants)", value: current.keyLogLines == 0 ? "none in the log" : "\(current.keyParticipants) (\(current.keyLogLines) log lines)"))
            e2ee.append(Row(label: "Encryption errors", value: "\(current.encryptionErrors)\(current.lastEncryptionError.map { ": \($0)" } ?? "")"))
        }
        e2ee.append(Row(label: "Note", value: "Shows whether encryption is on the media path and how many media keys Element Call got. It cannot show the keys or prove both sides hold the same key: packets arriving with level 0 and many concealed samples while somebody talks mean undecryptable audio."))
        sections.append(Section(title: "E2EE", rows: e2ee))

        var recording: [Row] = [
            Row(label: "Recording", value: current?.recording ?? "?"),
            Row(label: "Recordings sent", value: "\(native.recordingsSent), discarded \(native.recordingsDiscarded)")
        ]
        if let error = native.lastRecordingError {
            recording.append(Row(label: "Last recording error", value: error))
        }
        sections.append(Section(title: "Recordings", rows: recording))

        self.sections = sections
    }

    /// PSST (R-2701-IOS2 B): the native engine — no page: levels from the call's meters, E2EE from the core's frame
    /// encryption states and the members whose keys are missing.
    static func nativeSections(native: PsstPTTNativeDiagnostics, stats: PsstPTTNativeStats, now: Date) -> [Section] {
        var sections: [Section] = []
        sections.append(Section(title: "Microphone", rows: [
            Row(label: "Engine", value: native.engine),
            Row(label: "Mic permission", value: native.microphonePermission.rawValue),
            Row(label: "Mic published", value: stats.isMicrophonePublished ? "yes" : "no"),
            Row(label: "Mic muted", value: stats.isMicrophoneMuted ? "yes" : "no")
        ]))

        var session: [Row] = [
            Row(label: "PushToTalk channel", value: native.usesSystemChannel ? "yes" : "no"),
            Row(label: "Audio engine", value: stats.isAudioStarted ? "started" : "stopped"),
            Row(label: "Output", value: native.outputs.isEmpty ? "?" : native.outputs.joined(separator: ", ")),
            Row(label: "Input", value: native.inputs.isEmpty ? "?" : native.inputs.joined(separator: ", ")),
            Row(label: "Speaker override", value: "\(native.speakerOverrides)×"),
            Row(label: "App state", value: native.appState)
        ]
        if native.audioSessionEvents.isEmpty {
            session.append(Row(label: "Audio session", value: "no didActivate / didDeactivate yet"))
        }
        for (index, event) in native.audioSessionEvents.reversed().enumerated() {
            session.append(Row(label: index == 0 ? "Audio session" : "Audio session −\(index)",
                               value: "\(event.activated ? "didActivate" : "didDeactivate") \(time(event.date)) (\(ago(event.date, now: now)) ago)"))
        }
        sections.append(Section(title: "Audio session", rows: session))

        var audio: [Row] = [
            Row(label: "Level sent", value: level(stats.outboundLevel)),
            Row(label: "Level received", value: level(stats.inboundLevel)),
            Row(label: "Received", value: "\(bytes(stats.bytesReceived.map { Double($0) })), \(count(stats.packetsReceived.map { Double($0) })) packets"
                + (stats.packetsLost.map { ", lost \($0)" } ?? ""))
        ]
        if let concealed = stats.concealedFraction {
            audio.append(Row(label: "Concealed", value: String(format: "%.1f %%", concealed * 100)))
        }
        sections.append(Section(title: "Audio", rows: audio))

        var connection: [Row] = [
            Row(label: "Walkie-talkie", value: native.connection),
            Row(label: "Floor", value: native.floor),
            Row(label: "Call status", value: stats.status),
            Row(label: "Own media (SFU)", value: stats.ownMedia),
            Row(label: "Signalling", value: stats.signalling),
            Row(label: "Participants", value: "\(stats.members) (remote played \(stats.remoteMembers))"),
            Row(label: "Reconnects", value: "\(stats.reconnects)")
        ]
        if let error = stats.lastError {
            connection.append(Row(label: "Last media error", value: error))
        }
        connection.append(Row(label: "Floor unencrypted", value: "sent \(native.plainSent), failed \(native.plainFailed)"))
        connection.append(Row(label: "Floor encrypted", value: "sent \(native.encryptedSent), failed \(native.encryptedFailed)"))
        if let error = native.lastFloorError {
            connection.append(Row(label: "Last floor error", value: error))
        }
        sections.append(Section(title: "Connection", rows: connection))

        let decrypting = stats.decryptingMembers
        var e2ee: [Row] = [
            Row(label: "Frame encryption", value: stats.frameEncryption.isEmpty ? "no state yet"
                : stats.frameEncryption.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")),
            Row(label: "Decrypting members", value: "\(decrypting.ok)/\(decrypting.total)"),
            Row(label: "Members missing keys", value: stats.membersMissingKeys.isEmpty ? "none" : stats.membersMissingKeys.sorted().joined(separator: ", ")),
            Row(label: "Keys imported", value: "\(stats.keysImported)")
        ]
        e2ee.append(Row(label: "Note", value: "Media keys are exchanged by the MatrixRTC core (to-device, as Element Call web and Android do). A member missing keys for more than 10 s, or a state other than ok, means their audio cannot be decrypted here."))
        sections.append(Section(title: "E2EE", rows: e2ee))

        var recording: [Row] = [
            Row(label: "Recording", value: native.nativeRecorder ?? "idle"),
            Row(label: "Recordings sent", value: "\(native.recordingsSent), discarded \(native.recordingsDiscarded)")
        ]
        if let error = native.lastRecordingError {
            recording.append(Row(label: "Last recording error", value: error))
        }
        sections.append(Section(title: "Recordings", rows: recording))
        return sections
    }

    /// Plain text for the clipboard.
    public var text: String {
        var lines = ["psst walkie-talkie diagnostics \(ISO8601DateFormatter().string(from: generatedAt))"]
        for section in sections {
            lines.append("")
            lines.append("[\(section.title)]")
            for row in section.rows {
                lines.append("\(row.label): \(row.value)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Formatting

    static func level(_ value: Double?) -> String {
        guard let value else { return "–" }
        return String(format: "%.3f", value)
    }

    static func bytes(_ value: Double?) -> String {
        guard let value else { return "– B" }
        if value >= 1_048_576 { return String(format: "%.1f MB", value / 1_048_576) }
        if value >= 1024 { return String(format: "%.1f kB", value / 1024) }
        return "\(Int(value)) B"
    }

    static func count(_ value: Double?) -> String {
        value.map { "\(Int($0))" } ?? "–"
    }

    static func rate(_ current: Double?, _ previous: Double?, _ interval: TimeInterval) -> String {
        guard let current, let previous, interval > 0.2 else { return "" }
        let perSecond = max(0, current - previous) / interval
        return ", \(bytes(perSecond))/s"
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        return seconds < 120 ? "\(seconds) s" : "\(seconds / 60) min"
    }
}

/// PSST (R-2701-IOS A): one line per transmission in the app log (rageshake), so a report without the diagnostics
/// screen still says whether audio left this phone / arrived on the other one.
public enum PsstPTTTransmissionSummary {
    /// What changed between the page reports at the start and the end of a transmission (sent) or of somebody else's
    /// talk (received).
    public static func line(sending: Bool, start: PsstPTTPageStats?, end: PsstPTTPageStats?, maxLevel: Double?) -> String {
        guard let end else { return "PSST PTT: \(sending ? "sent" : "received"): no page stats" }
        let duration = start.map { end.time.timeIntervalSince($0.time) } ?? 0
        let level = maxLevel.map { String(format: "%.3f", $0) } ?? "–"
        if sending {
            let bytes = Int(max(0, (end.bytesSent ?? 0) - (start?.bytesSent ?? 0)))
            let track = end.liveMicTrack.map { "\($0.state)/muted=\($0.muted)/enabled=\($0.enabled)" } ?? "none"
            return "PSST PTT: sent \(String(format: "%.1f", duration)) s, \(bytes) B, max level \(level), mic \(track)"
        }
        let bytes = Int(max(0, (end.totalBytesReceived ?? 0) - (start?.totalBytesReceived ?? 0)))
        let paused = end.audioElements.filter(\.paused).count
        return "PSST PTT: received \(String(format: "%.1f", duration)) s, \(bytes) B, max level \(level), audio elements \(end.audioElements.count) (paused \(paused))"
    }
}
