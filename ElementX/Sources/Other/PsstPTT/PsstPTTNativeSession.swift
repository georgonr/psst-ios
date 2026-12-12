//
// PSST (R-2701-IOS2 B): the walkie-talkie's media without a web layer.
//
// Element X ships Element's native MatrixRTC core (the `ElementCall` package: the Rust matrix-rust-rtc core over
// LiveKit's native Rust SDK), which Element maintains for interop with Element Call web and Android — the same
// MatrixRTC memberships, the same per-participant media keys sent to-device, the same LiveKit SFU. The walkie-talkie
// uses it directly, without its call screen:
//
//   connect      MatrixRTCClient.room(roomID:format: .roomState) → joinCall(kind: .group(notify: nil)) (never rings)
//                → connectMedia() → publishMicrophone(muted: true)
//   transmit     setMicrophoneMuted(false) / (true)
//   audio        PushToTalk's didActivate → MatrixRTCCall.startAudio(), didDeactivate → stopAudio() — the system
//                activates the audio session, never the app (only without a push-to-talk channel, e.g. when the
//                framework is unavailable, does the session activate it itself)
//   end          leave() → room.shutdown() → releaseAudio()
//
// The core's client is made per account when the walkie-talkie service gets the session (``PsstPTTRTCContext``): its
// to-device subscription has no catch-up, so keys sent before a connect would otherwise be missed.
//
// Also here: the small protocol both engines implement (``PsstPTTMediaSession``; the old hidden Element Call web view
// stays as a fallback, „Diagnostika“ → „Záložný režim (webová vrstva)“) and the native recorder of own transmissions.
//

import AVFoundation
import ElementCall
import Foundation
import PsstPTT
import UIKit

// MARK: - The media session of a walkie-talkie

/// What a media session tells its walkie-talkie.
enum PsstPTTMediaEvent {
    /// Joined: the call's membership is out and the media is up (the microphone published, muted).
    case loaded
    /// The engine reported its microphone state (it may differ from what was asked).
    case microphoneChanged(isEnabled: Bool)
    /// The engine ended the session for good (the web page hung up). The walkie-talkie reconnects.
    case ended
    /// The media connection was lost (suspended app, network, the core gave up on the SFU). The walkie-talkie
    /// reconnects; the walkie-talkie itself and its system channel stay joined.
    case mediaLost(String)
    /// The web page finished recording a transmission (or says why it couldn't).
    case recording(PsstWalkieRecording.PageFile)
}

/// One connection of a walkie-talkie to its MatrixRTC session: the native core (default) or the hidden web view.
@MainActor
protocol PsstPTTMediaSession: AnyObject {
    var onEvent: ((PsstPTTMediaEvent) -> Void)? { get set }
    var engine: PsstPTTEngine { get }
    /// The page records own transmissions itself; with the native engine the app does (``PsstPTTTransmissionRecorder``).
    var recordsTransmissions: Bool { get }
    func start(in window: UIWindow?) async -> Bool
    func setMicrophoneEnabled(_ isEnabled: Bool)
    func play(_ tone: PsstPTTTone)
    /// The PushToTalk framework activated / deactivated the audio session.
    func audioSessionChanged(activated: Bool)
    func startRecording(id: Int)
    func stopRecording(id: Int)
    /// Web only: sets a capture WebKit muted back to active. Returns whether it had to.
    func ensureMicrophoneCaptureActive() -> Bool
    var microphoneCaptureStateText: String { get }
    var outboundLevel: Double? { get }
    var inboundLevel: Double? { get }
    var pageStats: PsstPTTPageStats? { get }
    var previousPageStats: PsstPTTPageStats? { get }
    var nativeStats: PsstPTTNativeStats? { get }
    func stop()
}

extension PsstPTTCallSession: PsstPTTMediaSession {
    var engine: PsstPTTEngine {
        .web
    }

    var recordsTransmissions: Bool {
        true
    }

    func audioSessionChanged(activated: Bool) {
        if activated {
            resumeAudio()
        }
    }

    var outboundLevel: Double? {
        stats?.outboundLevel
    }

    var inboundLevel: Double? {
        stats?.inboundLevel
    }

    var pageStats: PsstPTTPageStats? {
        stats
    }

    var previousPageStats: PsstPTTPageStats? {
        previousStats
    }

    var nativeStats: PsstPTTNativeStats? {
        nil
    }
}

// MARK: - The core's client of an account

@MainActor
final class PsstPTTRTCContext {
    let userID: String
    let client: MatrixRTCClient
    private(set) var signallingText = "?"
    private var signallingTask: Task<Void, Never>?

    init?(clientProxy: ClientProxyProtocol) {
        Self.installLogBridge()
        guard let backend = clientProxy.makeNativeCallBackend() else {
            MXLog.error("PSST PTT: no Matrix backend for the native walkie-talkie")
            return nil
        }
        userID = clientProxy.userID
        client = MatrixRTCClient(backend: backend)
        // Reading the signalling health makes the core's client now, not at the first connect.
        let updates = client.signallingUpdates()
        signallingTask = Task { [weak self] in
            for await health in updates {
                guard let self else { return }
                signallingText = Self.describe(health)
            }
        }
    }

    func stop() {
        signallingTask?.cancel()
        signallingTask = nil
    }

    private static func describe(_ health: MatrixRTCSignallingHealth) -> String {
        switch health {
        case .reachable:
            return "reachable"
        case .unreachable(let since):
            return "unreachable since \(PsstPTTNativeSession.timeText(since))"
        }
    }

    /// The core's own records in MXLog (rageshakes), like NativeCallStack's bridge; the core takes one subscriber, so
    /// whichever installs first serves both.
    private static func installLogBridge() {
        MatrixRTCLogging.install { record in
            let file = record.file ?? record.target
            let line = Int(record.line ?? 0)
            let message = "[NativeCall] \(record.target): \(record.message)"
            switch record.level {
            case .error: MXLog.error(message, file: file, line: line)
            case .warning: MXLog.warning(message, file: file, line: line)
            case .info: MXLog.info(message, file: file, line: line)
            case .debug: MXLog.debug(message, file: file, line: line)
            case .verbose: MXLog.verbose(message, file: file, line: line)
            }
        }
    }
}

// MARK: - The native media session

@MainActor
final class PsstPTTNativeSession: PsstPTTMediaSession {
    var onEvent: ((PsstPTTMediaEvent) -> Void)?

    let engine: PsstPTTEngine = .native
    let recordsTransmissions = false

    private let roomID: String
    private let context: PsstPTTRTCContext
    /// Without a push-to-talk channel nothing else activates the audio session.
    private let activatesAudioSession: Bool
    private let reconnects: Int

    private var rtcRoom: MatrixRTCRoom?
    private var rtcCall: MatrixRTCCall?
    private var media: MatrixRTCMediaSession?
    private var statusTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var microphoneTask: Task<Void, Never>?
    private var isStopped = false
    private var isAudioSessionActive: Bool
    private var isAudioStarted = false
    private var didActivateAudioSession = false
    private var wantsMicrophone = false
    private var isMicrophonePublished = false
    private var keysImported = 0
    private var lastError: String?
    private var tonePlayer: AVAudioPlayer?

    /// - Parameters:
    ///   - isAudioSessionActive: whether the system has the audio session active right now (a wake push activates it
    ///     before the session exists).
    ///   - activatesAudioSession: no push-to-talk channel stands behind this walkie-talkie, so the session activates the
    ///     audio session itself.
    init(roomID: String, context: PsstPTTRTCContext, isAudioSessionActive: Bool, activatesAudioSession: Bool, reconnects: Int) {
        self.roomID = roomID
        self.context = context
        self.isAudioSessionActive = isAudioSessionActive
        self.activatesAudioSession = activatesAudioSession
        self.reconnects = reconnects
    }

    /// Whether a new session activates the audio session itself: never while a push-to-talk channel stands behind the
    /// walkie-talkie (the framework owns it then), otherwise only in the foreground — and always where nothing else
    /// can (the simulator, an iOS app on a Mac).
    static func shouldActivateAudioSession(usesSystemChannel: Bool) -> Bool {
        if CallAudioSessionConfigurator.isSelfActivating {
            return true
        }
        return !usesSystemChannel && UIApplication.shared.applicationState == .active
    }

    // MARK: Lifecycle

    /// PSST (WALKIE-FIX 27.01.0): the teardown of the sessions before this one, in order. A new session starts only
    /// after it: a stopped engine still holds its voice-processing I/O unit, and a new engine enabling its own raised
    /// an Objective-C exception in AVAudioIONode.setVoiceProcessingEnabled (the SIGABRT of 27.01.0 (17), 11. 12. 2026,
    /// after a series of reconnects, each making a new session while the last one was still being torn down).
    private static var teardown: Task<Void, Never>?

    private static func enqueueTeardown(_ work: @escaping @MainActor () async -> Void) {
        let previous = teardown
        teardown = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    func start(in window: UIWindow?) async -> Bool {
        await Self.teardown?.value
        guard !isStopped else { return false }
        // The category only; the PushToTalk framework activates the session.
        do {
            try CallAudioSessionConfigurator.configure()
        } catch {
            MXLog.warning("PSST PTT: could not configure the audio session: \(error)")
        }

        let room: MatrixRTCRoom
        do {
            room = try await context.client.room(roomID: roomID, format: .roomState)
        } catch {
            return failStart("opening the room: \(error)", room: nil, call: nil)
        }
        guard !isStopped else {
            return failStart(nil, room: room, call: nil)
        }
        rtcRoom = room

        let call: MatrixRTCCall
        do {
            // A group call that never rings or notifies anybody.
            call = try await room.joinCall(kind: .group(notify: nil))
        } catch {
            return failStart("joining the call: \(error)", room: takeRoom(room), call: nil)
        }
        guard !isStopped else {
            return failStart(nil, room: takeRoom(room), call: call)
        }
        rtcCall = call
        follow(call)

        let mediaSession: MatrixRTCMediaSession
        do {
            mediaSession = try await call.connectMedia()
        } catch {
            return failStart("connecting media: \(error)", room: takeRoom(room), call: takeCall(call))
        }
        // No join / leave sounds: the walkie-talkie's own tones (or the system's) are the only ones.
        mediaSession.participantCapForJoinLeaveSounds = 0
        guard !isStopped else {
            return failStart(nil, room: takeRoom(room), call: takeCall(call))
        }
        media = mediaSession
        followEvents(mediaSession)

        do {
            // Muted in the publish itself: nothing leaves this phone before a press.
            try await mediaSession.publishMicrophone(muted: !wantsMicrophone)
        } catch {
            return failStart("publishing the microphone: \(error)", room: takeRoom(room), call: takeCall(call))
        }
        guard !isStopped else {
            return failStart(nil, room: takeRoom(room), call: takeCall(call))
        }
        isMicrophonePublished = true
        if mediaSession.isMicrophoneMuted == wantsMicrophone {
            setMicrophoneEnabled(wantsMicrophone)
        }

        if activatesAudioSession, !isAudioSessionActive {
            do {
                try CallAudioSessionConfigurator.activate()
                isAudioSessionActive = true
                didActivateAudioSession = true
            } catch {
                MXLog.error("PSST PTT: could not activate the audio session: \(error)")
            }
        }
        startAudioIfReady()
        MXLog.info("PSST PTT: native media connected in \(roomID) as \(call.localMemberID)")
        onEvent?(.loaded)
        return true
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        onEvent = nil
        statusTask?.cancel()
        statusTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        microphoneTask?.cancel()
        microphoneTask = nil
        tonePlayer?.stop()
        tonePlayer = nil
        let call = rtcCall
        let room = rtcRoom
        let deactivates = didActivateAudioSession
        rtcCall = nil
        rtcRoom = nil
        media = nil
        Self.enqueueTeardown {
            // Media, then the membership, then the room, then the audio (MatrixRTCCall's teardown order).
            await call?.leave()
            await room?.shutdown()
            await call?.releaseAudio()
            if deactivates {
                CallAudioSessionConfigurator.deactivate()
            }
        }
    }

    // MARK: Microphone, audio

    func setMicrophoneEnabled(_ isEnabled: Bool) {
        wantsMicrophone = isEnabled
        guard isMicrophonePublished, let media else { return }
        // In order: a release never overtakes its press.
        let previous = microphoneTask
        microphoneTask = Task {
            await previous?.value
            await media.setMicrophoneMuted(!isEnabled)
        }
    }

    func audioSessionChanged(activated: Bool) {
        isAudioSessionActive = activated
        if activated {
            startAudioIfReady()
        } else if isAudioStarted {
            rtcCall?.stopAudio()
            isAudioStarted = false
        }
    }

    private func startAudioIfReady() {
        guard isAudioSessionActive, !isAudioStarted, let rtcCall else { return }
        rtcCall.startAudio()
        isAudioStarted = true
    }

    /// The local tones, only while the audio session is active (with a system channel the system plays its own).
    func play(_ tone: PsstPTTTone) {
        guard PsstPTTPreferences.soundsEnabled(), isAudioSessionActive, let data = Self.toneData(tone) else { return }
        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = 0.6
            player.play()
            tonePlayer = player
        } catch {
            MXLog.warning("PSST PTT: could not play a tone: \(error.localizedDescription)")
        }
    }

    // The page's recording and WebKit's capture don't exist here.
    func startRecording(id: Int) { }

    func stopRecording(id: Int) { }

    func ensureMicrophoneCaptureActive() -> Bool {
        false
    }

    var microphoneCaptureStateText: String {
        "native"
    }

    // MARK: Levels, statistics

    private var levels: (outbound: Double?, inbound: Double?) {
        guard let media else { return (nil, nil) }
        return PsstPTTNativeStats.levels(media.audioLevels.mapValues { $0.level }, localMemberID: media.localMemberID)
    }

    var outboundLevel: Double? {
        levels.outbound
    }

    var inboundLevel: Double? {
        levels.inbound
    }

    var pageStats: PsstPTTPageStats? {
        nil
    }

    var previousPageStats: PsstPTTPageStats? {
        nil
    }

    var nativeStats: PsstPTTNativeStats? {
        var stats = PsstPTTNativeStats(time: .now)
        stats.signalling = context.signallingText
        stats.reconnects = reconnects
        stats.lastError = lastError
        stats.keysImported = keysImported
        stats.isAudioStarted = isAudioStarted
        stats.isMicrophonePublished = isMicrophonePublished
        guard let rtcCall else {
            stats.status = isStopped ? "stopped" : "joining"
            return stats
        }
        stats.status = Self.describe(rtcCall.status)
        stats.members = rtcCall.memberCount
        guard let media else {
            stats.ownMedia = "connecting"
            return stats
        }
        let current = levels
        stats.outboundLevel = current.outbound
        stats.inboundLevel = current.inbound
        stats.ownMedia = "\(media.interruptions.ownMedia)"
        stats.isMicrophoneMuted = media.isMicrophoneMuted
        stats.remoteMembers = media.tiles.order.filter { $0.id.kind == .person && $0.id.memberID != media.localMemberID }.count
        stats.membersMissingKeys = Array(media.membersMissingKeys)
        var encryption: [String: String] = [:]
        for (memberID, state) in media.frameEncryption {
            encryption[memberID] = "\(state)"
        }
        stats.frameEncryption = encryption
        var bytes: UInt64 = 0
        var packets: UInt64 = 0
        var lost: Int64 = 0
        var samples: UInt64 = 0
        var concealed: UInt64 = 0
        var hasStats = false
        for (stream, receive) in media.receiveStats where stream.kind == .microphone {
            hasStats = true
            bytes += receive.bytesReceived
            packets += receive.packetsReceived
            lost += receive.packetsLost
            samples += receive.totalSamplesReceived
            concealed += receive.concealedSamples
        }
        if hasStats {
            stats.bytesReceived = bytes
            stats.packetsReceived = packets
            stats.packetsLost = lost
            if samples > 0 {
                stats.concealedFraction = Double(concealed) / Double(samples)
            }
        }
        return stats
    }

    // MARK: Private

    /// Follows the core's status: an end the core made by itself (the SFU lost for good, the slot closed) is a lost
    /// connection — the walkie-talkie reconnects, it doesn't disconnect.
    private func follow(_ call: MatrixRTCCall) {
        let updates = call.statusUpdates
        statusTask = Task { [weak self] in
            for await status in updates {
                guard let self, !isStopped else { return }
                if case .ended(let reason) = status {
                    mediaEnded("\(reason)")
                    return
                }
            }
        }
    }

    private func followEvents(_ media: MatrixRTCMediaSession) {
        let events = media.events
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self, !isStopped else { return }
                if case .keyImported = event {
                    keysImported += 1
                }
            }
        }
    }

    private func mediaEnded(_ reason: String) {
        guard !isStopped else { return }
        MXLog.warning("PSST PTT: the native media session ended: \(reason)")
        lastError = reason
        let onEvent = onEvent
        // Everything is released; the walkie-talkie makes a new session.
        stop()
        onEvent?(.mediaLost(reason))
    }

    private func takeRoom(_ room: MatrixRTCRoom) -> MatrixRTCRoom? {
        guard rtcRoom === room else { return nil } // stop() has it already
        rtcRoom = nil
        return room
    }

    private func takeCall(_ call: MatrixRTCCall) -> MatrixRTCCall? {
        guard rtcCall === call else { return nil }
        rtcCall = nil
        media = nil
        return call
    }

    /// Releases what a failed (or stopped) start made, in MatrixRTCCall's order.
    private func failStart(_ error: String?, room: MatrixRTCRoom?, call: MatrixRTCCall?) -> Bool {
        if let error {
            lastError = error
            MXLog.error("PSST PTT: native media failed, \(error)")
        }
        statusTask?.cancel()
        statusTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        isMicrophonePublished = false
        Self.enqueueTeardown {
            await call?.leave()
            await room?.shutdown()
            await call?.releaseAudio()
        }
        return false
    }

    private static func describe(_ status: MatrixRTCCallStatus) -> String {
        switch status {
        case .connecting:
            return "connecting"
        case .calling:
            return "calling"
        case .connected(_, let isDegraded):
            return isDegraded ? "connected (degraded)" : "connected"
        case .ended(let reason):
            return "ended (\(reason))"
        }
    }

    nonisolated static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    /// The tone as a small 16-bit mono WAV (the beeps of PsstPTTTones).
    private static func toneData(_ tone: PsstPTTTone) -> Data? {
        let sampleRate = 24000.0
        var samples: [Int16] = []
        for beep in PsstPTTTones.beeps(tone) {
            let count = Int(beep.duration * sampleRate)
            for index in 0..<max(count, 0) {
                let time = Double(index) / sampleRate
                // 5 ms fade in / out against clicks.
                let fade = min(1, min(time, beep.duration - time) / 0.005)
                let value = sin(2 * Double.pi * beep.frequency * time) * 0.35 * max(0, fade)
                samples.append(Int16(value * Double(Int16.max)))
            }
            samples.append(contentsOf: [Int16](repeating: 0, count: Int(beep.pause * sampleRate)))
        }
        guard !samples.isEmpty else { return nil }
        var data = Data()
        func append32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append32(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append32(16)
        append16(1) // PCM
        append16(1) // mono
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate) * 2)
        append16(2)
        append16(16)
        data.append(contentsOf: Array("data".utf8))
        append32(byteCount)
        for sample in samples {
            append16(UInt16(bitPattern: sample))
        }
        return data
    }
}

// MARK: - Recording an own transmission (native engine)

/// Records the microphone while this device transmits (AAC in an .m4a), for the voice message in the parent room.
/// Started only once the audio session is active (PsstPTTRecordingGate) — the recorder never activates it itself.
@MainActor
final class PsstPTTTransmissionRecorder {
    struct Finished {
        let id: Int
        let url: URL
        let startedAt: Date
    }

    private var recorder: AVAudioRecorder?
    private var recordingID: Int?
    private var startedAt = Date()
    private(set) var stateText = "idle"

    /// Returns why it could not start, if it couldn't.
    func start(id: Int) -> String? {
        discard()
        let directory = URL.temporaryDirectory.appending(component: "PsstWalkieRecordings", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return "no directory: \(error.localizedDescription)"
        }
        let url = directory.appending(component: "native-\(id)-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                                       AVSampleRateKey: PsstWalkieRecording.sampleRate,
                                       AVNumberOfChannelsKey: 1,
                                       AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            guard recorder.record() else {
                try? FileManager.default.removeItem(at: url)
                stateText = "failed to start"
                return "the recorder refused to start"
            }
            self.recorder = recorder
            recordingID = id
            startedAt = .now
            stateText = "recording #\(id)"
            return nil
        } catch {
            stateText = "failed to start"
            return "recorder: \(error.localizedDescription)"
        }
    }

    /// Stops the recording of the transmission and hands over its file.
    func finish(id: Int) -> Finished? {
        guard let recorder, recordingID == id else { return nil }
        recorder.stop()
        self.recorder = nil
        recordingID = nil
        stateText = "idle (last #\(id))"
        return Finished(id: id, url: recorder.url, startedAt: startedAt)
    }

    /// Drops a recording nobody will send.
    func discard() {
        guard let recorder else { return }
        recorder.stop()
        recorder.deleteRecording()
        self.recorder = nil
        recordingID = nil
        stateText = "idle"
    }
}
