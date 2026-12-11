//
// PSST (R-2701 F): Apple's PushToTalk framework for the walkie-talkie — the system talk button (lock screen, Dynamic
// Island, headsets), the ephemeral push token registered with psst-wake, and the `pushtotalk` wake pushes.
//
// Apple's rules followed here (PushToTalk documentation, "Creating a Push to Talk app"):
//   - the channel manager is created as early as possible at launch, so restored channels and pushes are delivered;
//   - a channel is joined only from the foreground, after the user tapped „Pripojiť“;
//   - the system activates and deactivates the audio session (this file never does), and it plays the
//     microphone on / off sounds itself, so the app plays no start / end tone of its own while a channel is joined;
//   - `incomingPushResult` answers at once from local data (no network) and the RTC session is made sure of afterwards;
//   - when the remote speaker stops, the active remote participant is set back to nil.
//

import AVFoundation
import Foundation
import PsstCallDiagnostics
import PsstPTT
#if canImport(PushToTalk)
import PushToTalk
#endif
import UIKit

/// What the walkie-talkie hears from the system channel (on the main actor).
@MainActor
protocol PsstPTTSystemChannelDelegate: AnyObject {
    func systemChannelDidBeginTransmitting()
    func systemChannelDidEndTransmitting()
    func systemChannelFailedToBeginTransmitting()
    /// The user left the channel from the system UI (or the system ended it).
    func systemChannelDidLeave(roomID: String)
    /// A wake push for the room arrived: make sure the session is connected.
    func systemChannelReceivedWake(roomID: String, senderID: String?)
    func systemChannelReceivedToken(_ token: Data, roomID: String)
    /// PSST (R-2701-IOS A): the system activated (or deactivated) the audio session for a transmission.
    func systemChannelAudioSessionChanged(activated: Bool)
    /// PSST (R-2701-IOS2 B): the channel manager exists (or failed): a restored channel is known from now on.
    func systemChannelManagerReady()
}

/// Display names known on this device, readable from the synchronous push callback.
nonisolated final class PsstPTTNameCache: @unchecked Sendable {
    static let shared = PsstPTTNameCache()

    private let lock = NSLock()
    private var names: [String: String] = [:]

    func set(_ name: String, for userID: String) {
        lock.withLock { names[userID] = name }
    }

    func name(for userID: String) -> String? {
        lock.withLock { names[userID] }
    }
}

@MainActor
final class PsstPTTSystemChannel: NSObject {
    static let shared = PsstPTTSystemChannel()

    /// The PTT room joined as a system channel, if any.
    private(set) var joinedRoomID: String?
    private(set) var isTransmitting = false
    /// PSST (R-2701-IOS2 B): the system has the audio session active (didActivate … didDeactivate); a wake push activates
    /// it before the walkie-talkie's media exists.
    private(set) var isAudioActive = false
    /// PSST (R-2701-IOS2 B): creating the channel manager finished (successfully or not).
    private(set) var hasStarted = false
    weak var delegate: PsstPTTSystemChannelDelegate?

    private var token: Data?
    private var isStarting = false
    #if canImport(PushToTalk)
    private var manager: PTChannelManager?
    #endif

    /// Channel UUID → (room ID, name), for restoring channels and answering pushes without the session.
    nonisolated private static let channelsKey = "psst.ptt.systemChannels"

    var isAvailable: Bool {
        #if canImport(PushToTalk)
        manager != nil
        #else
        false
        #endif
    }

    /// Creates the channel manager (once, at launch).
    func start() {
        #if canImport(PushToTalk)
        guard manager == nil, !isStarting else { return }
        isStarting = true
        PTChannelManager.channelManager(delegate: self, restorationDelegate: self) { @Sendable createdManager, error in
            // The shared manager is only ever touched on the main actor from here on.
            nonisolated(unsafe) let manager = createdManager
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let channel = PsstPTTSystemChannel.shared
                    channel.isStarting = false
                    channel.hasStarted = true
                    defer { channel.delegate?.systemChannelManagerReady() } // PSST (R-2701-IOS2 B)
                    if let manager {
                        channel.manager = manager
                        MXLog.info("PSST PTT: channel manager ready, active channel: \(manager.activeChannelUUID?.uuidString ?? "none")")
                        if let active = manager.activeChannelUUID {
                            channel.joinedRoomID = Self.channel(active)?.roomID
                        }
                        // PSST (R-2701-IOS F): „Diagnostika hovorov“ shows whether a channel was restored at launch.
                        PsstCallDiag.record(.ptt, .pttManager, ["state": "ready",
                                                                CallDiagnosticsKey.channel: manager.activeChannelUUID?.uuidString ?? "none",
                                                                CallDiagnosticsKey.joinedRoomID: channel.joinedRoomID ?? "none"])
                    } else {
                        MXLog.error("PSST PTT: channel manager unavailable: \(error?.localizedDescription ?? "unknown error")")
                        PsstCallDiag.record(.ptt, .pttManager, ["state": "unavailable",
                                                                CallDiagnosticsKey.error: error?.localizedDescription ?? "unknown error"])
                    }
                }
            }
        }
        #else
        hasStarted = true
        delegate?.systemChannelManagerReady()
        #endif
    }

    /// Joins the room's system channel (only from the foreground, after a tap).
    func join(roomID: String, name: String) {
        #if canImport(PushToTalk)
        guard let manager else { return }
        let uuid = PsstPTTSpecs.channelUUID(roomID: roomID)
        Self.remember(uuid, roomID: roomID, name: name)
        joinedRoomID = roomID
        manager.requestJoinChannel(channelUUID: uuid, descriptor: PTChannelDescriptor(name: name, image: nil))
        #endif
    }

    func leave() {
        #if canImport(PushToTalk)
        guard let manager, let joinedRoomID else { return }
        self.joinedRoomID = nil
        isTransmitting = false
        isAudioActive = false
        manager.leaveChannel(channelUUID: PsstPTTSpecs.channelUUID(roomID: joinedRoomID))
        #endif
    }

    /// The in-app button: asks the system to begin; the floor follows in `didBeginTransmitting`.
    func requestBeginTransmitting() -> Bool {
        #if canImport(PushToTalk)
        guard let manager, let joinedRoomID else { return false }
        manager.requestBeginTransmitting(channelUUID: PsstPTTSpecs.channelUUID(roomID: joinedRoomID))
        return true
        #else
        return false
        #endif
    }

    func stopTransmitting() {
        #if canImport(PushToTalk)
        guard let manager, let joinedRoomID, isTransmitting else { return }
        manager.stopTransmitting(channelUUID: PsstPTTSpecs.channelUUID(roomID: joinedRoomID))
        #endif
    }

    /// Shows who talks in the system UI (and lets the system play their audio), or `nil` when they stopped.
    func setRemoteSpeaker(name: String?) {
        #if canImport(PushToTalk)
        guard let manager, let joinedRoomID else { return }
        let participant = name.map { PTParticipant(name: $0, image: nil) }
        manager.setActiveRemoteParticipant(participant, channelUUID: PsstPTTSpecs.channelUUID(roomID: joinedRoomID)) { @Sendable error in
            if let error {
                MXLog.warning("PSST PTT: setting the remote participant failed: \(error.localizedDescription)")
            }
        }
        #endif
    }

    func setConnected(_ isConnected: Bool) {
        #if canImport(PushToTalk)
        guard let manager, let joinedRoomID else { return }
        manager.setServiceStatus(isConnected ? .ready : .connecting, channelUUID: PsstPTTSpecs.channelUUID(roomID: joinedRoomID)) { @Sendable error in
            if let error {
                MXLog.warning("PSST PTT: setting the service status failed: \(error.localizedDescription)")
            }
        }
        #endif
    }

    /// The token of the joined channel (Apple: it only becomes active once a channel is joined).
    var currentToken: Data? {
        token
    }

    // MARK: - Private

    private func handleTransmission(began: Bool) {
        isTransmitting = began
        if began {
            delegate?.systemChannelDidBeginTransmitting()
        } else {
            delegate?.systemChannelDidEndTransmitting()
        }
    }

    private func handleToken(_ token: Data) {
        self.token = token
        if let joinedRoomID {
            delegate?.systemChannelReceivedToken(token, roomID: joinedRoomID)
        }
    }

    private func handleJoin(_ uuid: UUID) {
        guard let roomID = Self.channel(uuid)?.roomID else { return }
        joinedRoomID = roomID
        if let token {
            delegate?.systemChannelReceivedToken(token, roomID: roomID)
        }
    }

    private func handleLeave(_ uuid: UUID) {
        let roomID = Self.channel(uuid)?.roomID
        isTransmitting = false
        if joinedRoomID == roomID {
            joinedRoomID = nil
        }
        if let roomID {
            delegate?.systemChannelDidLeave(roomID: roomID)
        }
    }

    nonisolated static func channel(_ uuid: UUID) -> (roomID: String, name: String)? {
        guard let entry = (UserDefaults.standard.dictionary(forKey: channelsKey) as? [String: [String]])?[uuid.uuidString],
              entry.count == 2 else {
            return nil
        }
        return (entry[0], entry[1])
    }

    private static func remember(_ uuid: UUID, roomID: String, name: String) {
        var channels = (UserDefaults.standard.dictionary(forKey: channelsKey) as? [String: [String]]) ?? [:]
        channels[uuid.uuidString] = [roomID, name]
        UserDefaults.standard.set(channels, forKey: channelsKey)
    }
}

#if canImport(PushToTalk)

// MARK: - PTChannelManagerDelegate

// The framework calls these on its own queue: everything hops to the main actor, except the push result, which must be
// answered synchronously from local data.
extension PsstPTTSystemChannel: PTChannelManagerDelegate {
    nonisolated func channelManager(_ channelManager: PTChannelManager, didJoinChannel channelUUID: UUID, reason: PTChannelJoinReason) {
        MXLog.info("PSST PTT: joined system channel \(channelUUID.uuidString)")
        PsstCallDiag.record(.ptt, .pttChannel, roomID: Self.channel(channelUUID)?.roomID,
                            [CallDiagnosticsKey.action: "joined", "reason": String(reason.rawValue)]) // PSST (R-2701-IOS F)
        Task { @MainActor in PsstPTTSystemChannel.shared.handleJoin(channelUUID) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didLeaveChannel channelUUID: UUID, reason: PTChannelLeaveReason) {
        MXLog.info("PSST PTT: left system channel \(channelUUID.uuidString)")
        PsstCallDiag.record(.ptt, .pttChannel, roomID: Self.channel(channelUUID)?.roomID,
                            [CallDiagnosticsKey.action: "left", "reason": String(reason.rawValue)]) // PSST (R-2701-IOS F)
        Task { @MainActor in PsstPTTSystemChannel.shared.handleLeave(channelUUID) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToJoinChannel channelUUID: UUID, error: any Error) {
        MXLog.error("PSST PTT: failed to join the system channel: \(error.localizedDescription)")
        PsstCallDiag.record(.ptt, .pttChannel, roomID: Self.channel(channelUUID)?.roomID,
                            [CallDiagnosticsKey.action: "failedToJoin", CallDiagnosticsKey.error: error.localizedDescription]) // PSST (R-2701-IOS F)
        Task { @MainActor in
            let channel = PsstPTTSystemChannel.shared
            if channel.joinedRoomID == Self.channel(channelUUID)?.roomID {
                channel.joinedRoomID = nil // the walkie-talkie keeps working with the in-app button only
            }
        }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID, didBeginTransmittingFrom source: PTChannelTransmitRequestSource) {
        Task { @MainActor in PsstPTTSystemChannel.shared.handleTransmission(began: true) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, channelUUID: UUID, didEndTransmittingFrom source: PTChannelTransmitRequestSource) {
        Task { @MainActor in PsstPTTSystemChannel.shared.handleTransmission(began: false) }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToBeginTransmittingInChannel channelUUID: UUID, error: any Error) {
        MXLog.warning("PSST PTT: the system refused to begin transmitting: \(error.localizedDescription)")
        Task { @MainActor in
            PsstPTTSystemChannel.shared.isTransmitting = false
            PsstPTTSystemChannel.shared.delegate?.systemChannelFailedToBeginTransmitting()
        }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, failedToStopTransmittingInChannel channelUUID: UUID, error: any Error) {
        MXLog.warning("PSST PTT: the system failed to stop transmitting: \(error.localizedDescription)")
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, receivedEphemeralPushToken pushToken: Data) {
        Task { @MainActor in PsstPTTSystemChannel.shared.handleToken(pushToken) }
    }

    nonisolated func incomingPushResult(channelManager: PTChannelManager, channelUUID: UUID, pushPayload: [String: Any]) -> PTPushResult {
        let payload = PsstPTTPushPayload(pushPayload)
        guard let roomID = payload.roomID ?? Self.channel(channelUUID)?.roomID else {
            return .leaveChannel
        }
        let name = payload.senderID.flatMap { PsstPTTNameCache.shared.name(for: $0) ?? $0 } ?? pttTr("ptt_unknown_speaker")
        let senderID = payload.senderID
        Task { @MainActor in PsstPTTSystemChannel.shared.delegate?.systemChannelReceivedWake(roomID: roomID, senderID: senderID) }
        return .activeRemoteParticipant(PTParticipant(name: name, image: nil))
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didActivate audioSession: AVAudioSession) {
        MXLog.info("PSST PTT: the system activated the audio session")
        Task { @MainActor in
            PsstPTTSystemChannel.shared.isAudioActive = true // PSST (R-2701-IOS2 B)
            PsstPTTSystemChannel.shared.delegate?.systemChannelAudioSessionChanged(activated: true)
        }
    }

    nonisolated func channelManager(_ channelManager: PTChannelManager, didDeactivate audioSession: AVAudioSession) {
        MXLog.info("PSST PTT: the system deactivated the audio session")
        Task { @MainActor in
            PsstPTTSystemChannel.shared.isAudioActive = false // PSST (R-2701-IOS2 B)
            PsstPTTSystemChannel.shared.delegate?.systemChannelAudioSessionChanged(activated: false)
        }
    }
}

// MARK: - PTChannelRestorationDelegate

extension PsstPTTSystemChannel: PTChannelRestorationDelegate {
    nonisolated func channelDescriptor(restoredChannelUUID channelUUID: UUID) -> PTChannelDescriptor {
        PTChannelDescriptor(name: Self.channel(channelUUID)?.name ?? pttTr("ptt_title"), image: nil)
    }
}

#endif
