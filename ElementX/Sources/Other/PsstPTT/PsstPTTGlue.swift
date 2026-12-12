//
// PSST (R-2701 F): Vysielačka (walkie-talkie) — the Matrix SDK side.
//
// All codecs, the floor state machine, the flows, the registry of hidden PTT rooms and the views live in
// Components/PsstPTT (tested with `swift test`). This file connects them to the app:
//   PsstPTTSDKBackend      parent state, PTT room creation (raw createRoom), join, silent push rule, leave
//   PsstPTTService         the account's walkie-talkie: one connection at a time, the system channel, wake / token calls
//   PsstPTTWalkieTalkie    one connected walkie-talkie: floor events, RTC participants, the media session, tones
//
// PSST (R-2701-IOS2 B): the media session is native by default (PsstPTTNativeSession.swift: Element's MatrixRTC core
// with its native LiveKit stack, no web view); the hidden Element Call web view stays as a fallback. A joined
// walkie-talkie stays joined until „Odpojiť“ (or the system UI's leave): it is kept on this device
// (PsstPTTJoinedWalkieStore) and re-created without UI at every launch — also a background launch for a restored
// channel or a `pushtotalk` wake push — and a lost media connection is re-established (a wake push, the foreground, a
// transmission try at once), never turned into a disconnect.
//   PsstPTTRoomBar         the „Vysielačka“ bar of a group / channel whose walkie-talkie is on
//   PsstPTTDetailsModel    the admin toggle in the room details
//   PsstPTTRoomClassifier  marks PTT rooms (create type eu.macet.psst.ptt) so every room list hides them
// See DECISIONS R-2701 F.
//

import AVFoundation
import Combine
import Foundation
import MatrixRustSDK
import PsstCallDiagnostics
import PsstContacts
import PsstPTT
import PsstRooms
import SwiftUI

// MARK: - SDK backend

@MainActor
final class PsstPTTSDKBackend: PsstPTTBackend {
    let clientProxy: ClientProxyProtocol

    init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
    }

    var serverSession: PsstPTTServerSession? {
        PsstPTTService.serverSession(userID: clientProxy.userID)
    }

    func readState(roomID: String, eventType: String) async -> String? {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomStateAccess else {
            return nil
        }
        return await PsstRoomsState.read(eventType, room: room)
    }

    func sendState(roomID: String, eventType: String, contentJSON: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomStateAccess else {
            return false
        }
        if case .success = await room.psstSendStateEvent(eventType: eventType, contentJSON: contentJSON) {
            return true
        }
        return false
    }

    /// The SDK's createRoom has no create type and no custom initial state, so the exact spec body goes out directly.
    func createPTTRoom(parentRoomID: String) async -> String? {
        guard let serverSession, let request = PsstPTTServerRequests.createRoom(serverSession, parentRoomID: parentRoomID) else {
            return nil
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let roomID = PsstPTTServerRequests.roomID(ofCreateRoomResponse: data) else {
                MXLog.error("PSST PTT: creating the PTT room failed with HTTP \(status)")
                return nil
            }
            return roomID
        } catch {
            MXLog.error("PSST PTT: creating the PTT room failed: \(error)")
            return nil
        }
    }

    func joinRoom(_ roomID: String, via: [String]) async -> Bool {
        if case .success = await clientProxy.joinRoom(roomID, via: via) {
            return true
        }
        return false
    }

    func silenceRoom(_ roomID: String) async -> Bool {
        guard let serverSession, let request = PsstPTTServerRequests.silencePushRule(serverSession, roomID: roomID) else {
            return false
        }
        let status = (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode } ?? 0
        if status != 200 {
            MXLog.warning("PSST PTT: silencing the PTT room failed with HTTP \(status)")
        }
        return status == 200
    }

    func leaveRoom(_ roomID: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return true }
        // PSST (R-2701 F, QA): the creator stays. A restricted room needs a joined member allowed to invite to let the
        // next member in; in room version 12 that is only the creator, so without them nobody could join again.
        if proxy.infoPublisher.value.creators.contains(proxy.ownUserID) {
            return true
        }
        if case .success = await proxy.leaveRoom() {
            return true
        }
        return false
    }
}

// MARK: - Service

/// The walkie-talkie of the signed-in account. Only one walkie-talkie is connected at a time (the system allows one
/// push-to-talk channel), and a real call ends it.
@MainActor
final class PsstPTTService: ObservableObject {
    static let shared = PsstPTTService()

    @Published private(set) var active: PsstPTTWalkieTalkie?

    private(set) var userSession: UserSessionProtocol?
    private var window: (() -> UIWindow?)?
    private var pendingWakeRoomID: String?
    private var callCancellable: AnyCancellable?
    /// PSST (R-2701-IOS F): the PTT room a wake push or a restored channel is being reconnected to.
    private var resumingRoomID: String?
    private var incomingCallObserver: NSObjectProtocol?
    /// PSST (R-2701-IOS2 B): the native engine's MatrixRTC client of the account (made with the session: the core's
    /// to-device subscription has no catch-up).
    private var nativeRTCContext: PsstPTTRTCContext?
    private var becomeActiveObserver: NSObjectProtocol?
    /// The room of the account's ongoing call (a call has priority over the walkie-talkie).
    private var ongoingCallRoomID: String?

    private init() { }

    /// Called at launch (AppDelegate): Apple wants the channel manager as early as possible. The call manager's PushKit
    /// registry already exists by then (AppCoordinator, created in `Application.init`), and creating the channel manager
    /// is asynchronous, so nothing here can hold up an incoming call's report to CallKit.
    func startSystemChannel() {
        PsstPTTSystemChannel.shared.delegate = self
        PsstPTTSystemChannel.shared.start()
        // PSST (R-2701-IOS F): a call CallKit accepted makes the walkie-talkie stand down (ElementCallManager posts it).
        incomingCallObserver = NotificationCenter.default.addObserver(forName: .psstIncomingCallReported, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                PsstPTTService.shared.incomingCallReported()
            }
        }
        // PSST (R-2701-IOS2 B): the foreground reconnects the media at once and rejoins a system channel lost meanwhile.
        becomeActiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                PsstPTTService.shared.applicationDidBecomeActive()
            }
        }
    }

    /// PSST (R-2701-IOS F): an incoming call is ringing through CallKit. Calls have priority over push-to-talk: an own
    /// transmission stops at once, and a system channel no walkie-talkie stands behind (restored by the system but never
    /// reconnected) is left, so it can't hold the audio session or the system UI. A connected walkie-talkie stays
    /// joined while the call only rings; it is disconnected when the call is answered (`register`).
    func incomingCallReported() {
        let channel = PsstPTTSystemChannel.shared
        var action = "none"
        if channel.isTransmitting {
            channel.stopTransmitting()
            action = "stopTransmitting"
        }
        if leaveStaleSystemChannel(.incomingCall) {
            action += "+leaveStaleChannel"
        }
        PsstCallDiag.record(.ptt, .pttStandDown, [CallDiagnosticsKey.action: action,
                                                  CallDiagnosticsKey.joinedRoomID: channel.joinedRoomID ?? "none",
                                                  CallDiagnosticsKey.hasActiveWalkie: String(active != nil)])
    }

    /// PSST (R-2701-IOS F): leaves the system channel when no walkie-talkie is connected behind it (and none is being
    /// reconnected). Returns whether it left. PSST (R-2701-IOS2 B): the channel of the joined walkie-talkie is never
    /// "stale" for a ringing call — the walkie-talkie behind it is being re-created (PsstPTTChannelPolicy).
    @discardableResult
    private func leaveStaleSystemChannel(_ reason: PsstPTTChannelPolicy.Reason) -> Bool {
        let channel = PsstPTTSystemChannel.shared
        guard let userSession, let joinedRoomID = channel.joinedRoomID else { return false }
        var reconnecting = Set<String>()
        if let resumingRoomID {
            reconnecting.insert(resumingRoomID)
        }
        if let pendingWakeRoomID {
            reconnecting.insert(pendingWakeRoomID)
        }
        let joinedWalkieRoomID = PsstPTTJoinedWalkieStore.load(userID: userSession.clientProxy.userID)?.pttRoomID
        guard PsstPTTChannelPolicy.shouldLeave(joinedRoomID: joinedRoomID, activeRoomID: active?.pttRoomID,
                                               joinedWalkieRoomID: joinedWalkieRoomID, reconnectingRoomIDs: reconnecting,
                                               reason: reason) else {
            return false
        }
        MXLog.info("PSST PTT: leaving the system channel of \(joinedRoomID), no walkie-talkie is connected behind it (\(reason.rawValue))")
        channel.leave()
        return true
    }

    /// Called by ChatsTabFlowCoordinator once the session is up.
    func register(userSession: UserSessionProtocol, window: @escaping () -> UIWindow?) {
        if let current = self.userSession, current.clientProxy.userID != userSession.clientProxy.userID {
            disconnect()
        }
        self.userSession = userSession
        self.window = window
        // PSST (R-2701-IOS2 B): the core's client of this account, from now on (not at the first connect).
        _ = rtcContext(for: userSession.clientProxy)
        callCancellable = userSession.elementCallService.ongoingCallRoomIDPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] roomID in
                guard let self else { return }
                ongoingCallRoomID = roomID
                guard roomID != nil else { return }
                // A call has priority: the walkie-talkie disconnects as on „Odpojiť“ (R-2701-IOS F, kept).
                guard active != nil else {
                    PsstPTTJoinedWalkieStore.clear()
                    leaveStaleSystemChannel(.callStarted) // PSST (R-2701-IOS F)
                    return
                }
                MXLog.info("PSST PTT: a call started, leaving the walkie-talkie")
                disconnect()
            }
        restoreIfNeeded()
    }

    /// PSST (R-2701-IOS2 B): the native engine's client of the account.
    func rtcContext(for clientProxy: ClientProxyProtocol) -> PsstPTTRTCContext? {
        if let existing = nativeRTCContext, existing.userID == clientProxy.userID {
            return existing
        }
        nativeRTCContext?.stop()
        let created = PsstPTTRTCContext(clientProxy: clientProxy)
        nativeRTCContext = created
        return created
    }

    /// PSST (R-2701-IOS2 B): re-creates the walkie-talkie joined on this device, without UI — a wake push waiting for
    /// the session, a channel the system restored, or the one kept in PsstPTTJoinedWalkieStore (after the app was
    /// killed or the phone rebooted). Waits for the channel manager, so a restored channel is known first.
    private func restoreIfNeeded() {
        guard let userSession, PsstPTTSystemChannel.shared.hasStarted else { return }
        if let pendingWakeRoomID {
            self.pendingWakeRoomID = nil
            Task { await resume(pttRoomID: pendingWakeRoomID) }
            return
        }
        guard active == nil else { return }
        if let restored = PsstPTTSystemChannel.shared.joinedRoomID {
            // The system kept the channel across a relaunch: reconnect the session behind it.
            Task { await resume(pttRoomID: restored) }
        } else if let joined = PsstPTTJoinedWalkieStore.load(userID: userSession.clientProxy.userID) {
            MXLog.info("PSST PTT: restoring the joined walkie-talkie \(joined.pttRoomID)")
            Task { await resume(pttRoomID: joined.pttRoomID) }
        }
    }

    /// PSST (R-2701-IOS2 B): the app came to the foreground.
    func applicationDidBecomeActive() {
        guard userSession != nil else { return }
        guard let active else {
            restoreIfNeeded()
            return
        }
        rejoinSystemChannelIfNeeded(active)
        Task { await active.ensureConnected(now: true) }
    }

    /// PSST (R-2701-IOS2 B): the system channel of the joined walkie-talkie is gone (not restored, or left by the system
    /// while the app was away): joined again, only from the foreground (Apple's rule).
    private func rejoinSystemChannelIfNeeded(_ walkieTalkie: PsstPTTWalkieTalkie) {
        let channel = PsstPTTSystemChannel.shared
        guard channel.isAvailable, channel.joinedRoomID == nil, UIApplication.shared.applicationState == .active,
              walkieTalkie.connection != .failed, let userID = userSession?.clientProxy.userID,
              PsstPTTJoinedWalkieStore.load(userID: userID)?.pttRoomID == walkieTalkie.pttRoomID else {
            return
        }
        MXLog.info("PSST PTT: joining the system channel of the joined walkie-talkie \(walkieTalkie.pttRoomID) again")
        channel.join(roomID: walkieTalkie.pttRoomID, name: pttTr("ptt_channel_name", walkieTalkie.parentName))
        walkieTalkie.systemChannelChanged()
    }

    var backend: PsstPTTSDKBackend? {
        userSession.map { PsstPTTSDKBackend(clientProxy: $0.clientProxy) }
    }

    nonisolated static func serverSession(userID: String) -> PsstPTTServerSession? {
        guard let session = PsstStateFetcher.shared.session(userID: userID),
              let url = URL(string: session.homeserverURL) else {
            return nil
        }
        return PsstPTTServerSession(homeserverURL: url, accessToken: session.accessToken)
    }

    /// The tap on „Pripojiť“ in the parent room.
    func connect(pttRoomID: String, parentRoomID: String, parentName: String) async {
        guard let userSession else { return }
        if let active {
            // A failed walkie-talkie stays up (so the bar can say so) until the next try.
            guard active.pttRoomID != pttRoomID || active.connection == .failed else { return }
            disconnect()
        }
        let walkieTalkie = PsstPTTWalkieTalkie(pttRoomID: pttRoomID, parentRoomID: parentRoomID, parentName: parentName,
                                               userSession: userSession, window: window)
        active = walkieTalkie
        // PSST (R-2701-IOS2 B): joined until „Odpojiť“, across app termination and reboots.
        PsstPTTJoinedWalkieStore.save(PsstPTTJoinedWalkie(userID: userSession.clientProxy.userID, pttRoomID: pttRoomID,
                                                          parentRoomID: parentRoomID, parentName: parentName, joinedAt: .now))
        await walkieTalkie.start(joinsSystemChannel: true)
        if !walkieTalkie.isRoomJoined, self.active === walkieTalkie {
            // The PTT room could not be joined (the bar says so): nothing to restore.
            PsstPTTJoinedWalkieStore.clear()
        }
    }

    /// „Odpojiť“: hang up and leave the system channel. PSST (R-2701-UX A0.4): the PTT room membership is kept, so the
    /// „Vysielačka“ tab can show who is connected and who speaks; see ``leavePTTRoom(parentRoomID:)``.
    func disconnect() {
        // PSST (R-2701-IOS2 B): the only way (with the system UI's leave and a call) the joined walkie-talkie ends.
        PsstPTTJoinedWalkieStore.clear()
        guard let active else {
            // PSST (R-2701-IOS F): no walkie-talkie, but the system may still have its channel joined (restored).
            leaveStaleSystemChannel(.disconnect)
            return
        }
        self.active = nil
        active.stop(leavesRoom: false)
        unregisterToken(roomID: active.pttRoomID)
        if PsstPTTSystemChannel.shared.joinedRoomID == active.pttRoomID {
            PsstPTTSystemChannel.shared.leave()
        }
    }

    /// A wake push, a restored system channel or (PSST R-2701-IOS2 B) the joined walkie-talkie kept on this device:
    /// re-create the walkie-talkie without UI and connect its media at once.
    private func resume(pttRoomID: String) async {
        guard let userSession else {
            pendingWakeRoomID = pttRoomID
            return
        }
        if let active, active.pttRoomID == pttRoomID, active.connection != .failed {
            await active.ensureConnected(now: true)
            return
        }
        // A wake push and the restore at launch can ask for the same room at once.
        guard resumingRoomID != pttRoomID else { return }
        resumingRoomID = pttRoomID
        defer {
            if resumingRoomID == pttRoomID {
                resumingRoomID = nil
            }
        }
        let userID = userSession.clientProxy.userID
        let joined = PsstPTTJoinedWalkieStore.load(userID: userID)
        var parentRoomID: String?
        var parentName = pttTr("ptt_title")
        if let joined, joined.pttRoomID == pttRoomID {
            // Known without the network: a background launch connects at once.
            parentRoomID = joined.parentRoomID
            parentName = joined.parentName
        } else if let backend,
                  let parent = PsstPTTRoomState(json: await backend.readState(roomID: pttRoomID, eventType: PsstPTTEventType.room)) {
            parentRoomID = parent.parentRoomID
            if case .joined(let proxy) = await userSession.clientProxy.roomForIdentifier(parent.parentRoomID),
               let name = proxy.infoPublisher.value.displayName {
                parentName = name
            }
        }
        guard let parentRoomID else {
            MXLog.warning("PSST PTT: cannot resume \(pttRoomID), its parent is unknown")
            // PSST (R-2701-IOS2 B): the channel is left only when the PTT room itself is gone; unknown for now (the
            // store still loading) is retried at the next foreground or wake push.
            switch await userSession.clientProxy.roomForIdentifier(pttRoomID) {
            case .left?, .banned?:
                if joined?.pttRoomID == pttRoomID {
                    PsstPTTJoinedWalkieStore.clear()
                }
                if active == nil, PsstPTTSystemChannel.shared.joinedRoomID == pttRoomID {
                    leaveStaleSystemChannel(.roomGone)
                }
            default:
                break
            }
            return
        }
        // A call has priority (it started while this was looking the room up).
        guard ongoingCallRoomID == nil else { return }
        if let active, active.pttRoomID == pttRoomID, active.connection != .failed {
            await active.ensureConnected(now: true)
            return
        }
        active?.stop(leavesRoom: false)
        let walkieTalkie = PsstPTTWalkieTalkie(pttRoomID: pttRoomID, parentRoomID: parentRoomID, parentName: parentName,
                                               userSession: userSession, window: window)
        active = walkieTalkie
        if joined?.pttRoomID != pttRoomID {
            // A channel the system kept, or a wake for it: this is the walkie-talkie joined on this device.
            PsstPTTJoinedWalkieStore.save(PsstPTTJoinedWalkie(userID: userID, pttRoomID: pttRoomID, parentRoomID: parentRoomID,
                                                              parentName: parentName, joinedAt: .now))
        }
        rejoinSystemChannelIfNeeded(walkieTalkie)
        await walkieTalkie.start(joinsSystemChannel: false)
    }

    /// PSST (R-2701-UX A0.4): the PTT room is left only when the parent is left or its walkie-talkie is turned off.
    func leavePTTRoom(parentRoomID: String) {
        if active?.parentRoomID == parentRoomID {
            disconnect()
        } else if active == nil, let userID = userSession?.clientProxy.userID,
                  PsstPTTJoinedWalkieStore.load(userID: userID)?.parentRoomID == parentRoomID {
            disconnect() // PSST (R-2701-IOS2 B): joined but not re-created yet
        }
        guard let pttRoomID = PsstPTTRoomRegistry.shared.pttRoom(forParent: parentRoomID), let backend else { return }
        Task {
            guard case .joined = await backend.clientProxy.roomForIdentifier(pttRoomID) else { return }
            MXLog.info("PSST PTT: leaving the PTT room of \(parentRoomID)")
            _ = await backend.leaveRoom(pttRoomID)
        }
    }

    // MARK: psst-wake

    func wake(roomID: String) {
        guard let userID = userSession?.clientProxy.userID, let session = Self.serverSession(userID: userID),
              let request = PsstPTTServerRequests.wake(session, roomID: roomID) else {
            return
        }
        Self.fireAndForget(request, label: "wake")
    }

    private func registerToken(_ token: Data, roomID: String) {
        guard let clientProxy = userSession?.clientProxy, let deviceID = clientProxy.deviceID,
              let session = Self.serverSession(userID: clientProxy.userID),
              let request = PsstPTTServerRequests.register(session, roomID: roomID, token: token, deviceID: deviceID) else {
            return
        }
        Self.fireAndForget(request, label: "register")
    }

    private func unregisterToken(roomID: String) {
        guard let clientProxy = userSession?.clientProxy, let deviceID = clientProxy.deviceID,
              let session = Self.serverSession(userID: clientProxy.userID),
              let request = PsstPTTServerRequests.unregister(session, roomID: roomID, deviceID: deviceID) else {
            return
        }
        Self.fireAndForget(request, label: "unregister")
    }

    private nonisolated static func fireAndForget(_ request: URLRequest, label: String) {
        Task.detached {
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status != 200 {
                    MXLog.info("PSST PTT: \(label) answered HTTP \(status)")
                }
            } catch {
                MXLog.info("PSST PTT: \(label) failed: \(error.localizedDescription)")
            }
        }
    }
}

extension PsstPTTService: PsstPTTSystemChannelDelegate {
    func systemChannelDidBeginTransmitting() {
        active?.systemDidBeginTransmitting()
    }

    func systemChannelDidEndTransmitting() {
        active?.systemDidEndTransmitting()
    }

    func systemChannelFailedToBeginTransmitting() {
        active?.systemFailedToBeginTransmitting()
    }

    func systemChannelDidLeave(roomID: String) {
        // A failed walkie-talkie leaves the system channel itself and stays up to show the failure.
        guard let active, active.pttRoomID == roomID, active.connection != .failed else { return }
        // Left from the system UI: same as „Odpojiť“ (the system channel is already gone; the PTT room is kept).
        PsstPTTJoinedWalkieStore.clear() // PSST (R-2701-IOS2 B)
        active.stop(leavesRoom: false)
        unregisterToken(roomID: roomID)
        self.active = nil
    }

    func systemChannelReceivedWake(roomID: String, senderID: String?) {
        // PSST (R-2701-IOS2 B): the system activates the audio session for the speaker; the media connects now.
        Task { await resume(pttRoomID: roomID) }
    }

    func systemChannelManagerReady() {
        // PSST (R-2701-IOS2 B): the restored channel (or none) is known now.
        if let active {
            rejoinSystemChannelIfNeeded(active)
        } else {
            restoreIfNeeded()
        }
    }

    func systemChannelReceivedToken(_ token: Data, roomID: String) {
        registerToken(token, roomID: roomID)
    }

    func systemChannelAudioSessionChanged(activated: Bool) {
        active?.audioSessionChanged(activated: activated)
    }
}

// MARK: - One connected walkie-talkie

@MainActor
final class PsstPTTWalkieTalkie: ObservableObject {
    let pttRoomID: String
    let parentRoomID: String
    let parentName: String

    @Published private(set) var connection: PsstPTTConnection = .disconnected
    @Published private(set) var floorStatus: PsstPTTFloorStatus = .idle
    @Published private(set) var speakerName: String?
    @Published private(set) var connectedCount = 0
    /// PSST (R-2701-UX A3): who is connected (active RTC memberships in the PTT room).
    @Published private(set) var connectedUserIDs: [String] = []
    /// PSST (R-2701-UX QA, Q4): why the last take could not be sent (shown until dismissed or the next press).
    @Published private(set) var sendFailure: PsstPTTSendFailure?
    /// PSST (WALKIE-FIX 27.01.0): why the walkie-talkie is `.failed` (the screen shows it with „Skúsiť znova“).
    @Published private(set) var connectFailure: PsstPTTConnectFailure?
    /// PSST (R-2701-IOS B): the own account has devices that make encrypted messages fail (the small notice; the
    /// walkie-talkie itself keeps working).
    @Published private(set) var hasUnsignedDevices = false
    /// PSST (R-2701-IOS B): the own device IDs an encrypted send was refused for.
    private(set) var unsignedErrorDeviceIDs = Set<String>()

    private let userSession: UserSessionProtocol
    private let window: (() -> UIWindow?)?
    private let floorControl: PsstPTTFloor
    private let floorDelivery: PsstPTTFloorDelivery
    private var sawUnsignedDeviceError = false
    private var auditFoundUnsignedDevices = false
    /// PSST (R-2701-IOS A): the app side of the diagnostics.
    private var nativeDiagnostics = PsstPTTNativeDiagnostics()
    private var monitorTask: Task<Void, Never>?
    private var isMicrophoneOn = false
    private var transmissionWindow: TalkWindow?
    private var receptionWindow: TalkWindow?
    /// PSST (R-2701-IOS D): recordings of the own transmissions (only when the parent room is encrypted).
    private var parentIsEncrypted = false
    private var recordingID = 0
    private var recordingStarts: [Int: Date] = [:]
    /// PSST (R-2701-IOS2 B): transmissions the web page records (the rest the app records natively).
    private var pageRecordingIDs = Set<Int>()
    private let recorder = PsstPTTTransmissionRecorder()
    private var recordingGate = PsstPTTRecordingGate()

    /// The page reports at the start of a transmission / of somebody's talk, and the loudest level since.
    private struct TalkWindow {
        var start: PsstPTTPageStats?
        var startedAt: Date
        var maxLevel: Double = 0
    }
    private var pttRoom: JoinedRoomProxyProtocol?
    /// PSST (R-2701-IOS2 B): the native session (default) or the web view (fallback).
    private var callSession: PsstPTTMediaSession?
    /// PSST (R-2701-IOS2 B): reconnecting a lost media connection.
    private var backoff = PsstPTTReconnectBackoff()
    private var retryTask: Task<Void, Never>?
    private var isConnectingMedia = false
    private var reconnectCount = 0
    /// The native session activated the audio session itself (no system channel stood behind it).
    private var sessionActivatesAudio = false
    /// A transmission the system began (lock screen, headset) while the media was reconnecting.
    private var pendingSystemTransmit = false
    private var pendingSystemTransmitCount = 0
    private var floorSubscription: TaskHandle?
    private var cancellables = Set<AnyCancellable>()
    private var sendChain: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    /// PSST (WALKIE-FIX 27.01.0): the running connect (15 s deadline) and what follows its failure.
    private var attempt: PsstPTTConnectAttempt?
    private var connectPolicy = PsstPTTConnectPolicy(isUserInitiated: true)
    private var hasBegunConnecting = false
    private var isLoaded = false
    private var isStopped = false
    /// The in-app button is held (with the system channel the floor follows the system's begin / end).
    private var isInAppPressed = false
    private var isAwaitingSystemBegin = false

    init(pttRoomID: String, parentRoomID: String, parentName: String, userSession: UserSessionProtocol, window: (() -> UIWindow?)?) {
        self.pttRoomID = pttRoomID
        self.parentRoomID = parentRoomID
        self.parentName = parentName
        self.userSession = userSession
        self.window = window
        floorControl = PsstPTTFloor(ownUserID: userSession.clientProxy.userID, initialSeq: Int(Date().timeIntervalSince1970))
        floorDelivery = PsstPTTFloorDelivery(ownUserID: userSession.clientProxy.userID)
    }

    private var usesSystemChannel: Bool {
        PsstPTTSystemChannel.shared.joinedRoomID == pttRoomID
    }

    // MARK: Lifecycle

    /// PSST (R-2701-IOS2 B): the PTT room is joined (the walkie-talkie is set up; only its media may be missing).
    var isRoomJoined: Bool {
        pttRoom != nil
    }

    func start(joinsSystemChannel: Bool) async {
        guard !isStopped, pttRoom == nil else { return }
        connection = .connecting
        if !hasBegunConnecting {
            // PSST (WALKIE-FIX 27.01.0): the user's tap (or a restore) decides what a failure does; retries keep it.
            hasBegunConnecting = true
            connectPolicy = PsstPTTConnectPolicy(isUserInitiated: joinsSystemChannel)
        }
        if attempt == nil {
            beginAttempt() // 15 s for the join and the media together
        }
        // PSST (R-2701-IOS2 B): a PTT room joined before is used as it is (a background launch connects without a
        // join request first).
        var room: JoinedRoomProxyProtocol?
        if case .joined(let joined) = await userSession.clientProxy.roomForIdentifier(pttRoomID) {
            room = joined
        } else {
            let backend = PsstPTTSDKBackend(clientProxy: userSession.clientProxy)
            if let error = await PsstPTTFlows.join(pttRoomID: pttRoomID, parentRoomID: parentRoomID, backend: backend) {
                MXLog.error("PSST PTT: joining the PTT room failed: \(error)")
            } else if case .joined(let joined) = await userSession.clientProxy.roomForIdentifier(pttRoomID) {
                room = joined
            }
        }
        guard !isStopped, attempt?.outcome == nil else { return } // the deadline already ended this connect
        guard let room else {
            // The user's tap: the screen says so at once. Restoring (offline at launch?): tried again a few times.
            connectFailed(.roomUnavailable) { walkieTalkie in
                await walkieTalkie.start(joinsSystemChannel: false)
            }
            return
        }
        pttRoom = room
        await cacheNames()
        observe(room)
        startMonitor()
        Task { [weak self] in await self?.auditOwnDevices() }
        if joinsSystemChannel, PsstPTTSystemChannel.shared.isAvailable, PsstPTTPreferences.systemChannelEnabled() {
            PsstPTTSystemChannel.shared.join(roomID: pttRoomID, name: pttTr("ptt_channel_name", parentName))
        }
        await ensureConnected(now: true)
    }

    /// Starts the media session if it isn't running. PSST (R-2701-IOS2 B): `now` (a wake push, the foreground, a
    /// transmission) doesn't wait for a scheduled retry.
    func ensureConnected(now: Bool = false) async {
        guard !isStopped, let pttRoom else { return }
        if now, retryTask != nil {
            retryTask?.cancel()
            retryTask = nil
            backoff.reset()
        }
        guard callSession == nil, !isConnectingMedia, retryTask == nil else { return }
        isConnectingMedia = true
        defer { isConnectingMedia = false }
        if attempt == nil || attempt?.outcome != nil {
            beginAttempt() // a reconnect (after a drop, a wake, the foreground): 15 s again
        }

        let session: PsstPTTMediaSession
        var engine = PsstPTTEngine.current()
        let nativeContext = engine == .native ? PsstPTTService.shared.rtcContext(for: userSession.clientProxy) : nil
        if engine == .native, nativeContext == nil {
            MXLog.error("PSST PTT: the native engine is unavailable, using the web layer")
            engine = .web
        }
        if engine == .native, let nativeContext {
            let isSystemAudio = usesSystemChannel
            let activatesAudio = PsstPTTNativeSession.shouldActivateAudioSession(usesSystemChannel: isSystemAudio)
            sessionActivatesAudio = activatesAudio
            session = PsstPTTNativeSession(roomID: pttRoomID, context: nativeContext,
                                           isAudioSessionActive: isSystemAudio && PsstPTTSystemChannel.shared.isAudioActive,
                                           activatesAudioSession: activatesAudio, reconnects: reconnectCount)
        } else {
            sessionActivatesAudio = false
            guard let webSession = PsstPTTCallSession(roomProxy: pttRoom, clientProxy: userSession.clientProxy,
                                                      elementCallBaseURL: userSession.userSettings.app.elementCallBaseURLOverride
                                                          ?? userSession.userSettings.app.elementCallBaseURL) else {
                mediaLost("the web session could not be made")
                return
            }
            session = webSession
        }
        callSession = session
        isLoaded = false
        connection = .connecting
        PsstPTTSystemChannel.shared.setConnected(false)
        session.onEvent = { [weak self, weak session] event in
            guard let self, let session, callSession === session else { return }
            handle(event)
        }
        MXLog.info("PSST PTT: connecting the \(engine.rawValue) media of \(pttRoomID)")
        let started = await session.start(in: window?())
        guard callSession === session else { return }
        if !started {
            mediaLost("the media session did not start")
        }
    }

    /// PSST (R-2701-IOS2 B): the media connection is gone (suspended app, network, the core or the page ended it). The
    /// walkie-talkie and its system channel stay joined; the media is made again (sooner when asked: ensureConnected).
    /// PSST (WALKIE-FIX 27.01.0): `isFailure` false only when the session is made again on purpose (the system channel
    /// took the audio); every real loss counts towards ``PsstPTTConnectPolicy`` — a few automatic tries, then the error.
    private func mediaLost(_ reason: String, failure: PsstPTTConnectFailure = .mediaFailed, isFailure: Bool = true) {
        guard !isStopped else { return }
        MXLog.warning("PSST PTT: the walkie-talkie media was lost (\(reason))")
        let session = callSession
        callSession = nil
        session?.onEvent = nil
        session?.stop()
        isLoaded = false
        reconnectCount += 1
        PsstPTTSystemChannel.shared.setConnected(false)
        guard isFailure else {
            connection = .connecting
            return
        }
        connectFailed(failure) { walkieTalkie in
            await walkieTalkie.ensureConnected()
        }
    }

    /// PSST (WALKIE-FIX 27.01.0): a new 15-second connect.
    private func beginAttempt() {
        attempt?.cancel()
        let attempt = PsstPTTConnectAttempt()
        attempt.onFinish = { [weak self] outcome in
            guard let self, case .failed(let failure) = outcome else { return }
            MXLog.error("PSST PTT: the walkie-talkie did not connect in \(PsstPTTConnectAttempt.limitSeconds) s (\(failure.rawValue))")
            if callSession != nil {
                mediaLost("timeout", failure: failure)
            } else {
                connectFailed(failure) { walkieTalkie in
                    if walkieTalkie.isRoomJoined {
                        await walkieTalkie.ensureConnected()
                    } else {
                        await walkieTalkie.start(joinsSystemChannel: false)
                    }
                }
            }
        }
        self.attempt = attempt
        attempt.begin()
    }

    /// PSST (WALKIE-FIX 27.01.0): a connect failed — try again (a connected or restored walkie-talkie, at most
    /// ``PsstPTTConnectPolicy/maxAutomaticRetries`` times) or show the error with „Skúsiť znova“. Never „Pripája sa…“
    /// without an end.
    private func connectFailed(_ failure: PsstPTTConnectFailure, retry: @escaping @MainActor @Sendable (PsstPTTWalkieTalkie) async -> Void) {
        guard !isStopped else { return }
        let running = attempt
        attempt = nil
        running?.cancel()
        switch connectPolicy.failed(failure) {
        case .retry:
            MXLog.warning("PSST PTT: connect failed (\(failure.rawValue)), trying again (\(connectPolicy.retries)/\(PsstPTTConnectPolicy.maxAutomaticRetries))")
            connection = .connecting
            scheduleRetry(retry)
        case .giveUp(let shown):
            MXLog.error("PSST PTT: connect failed (\(shown.rawValue)), showing the error")
            fail(shown)
        }
    }

    private func scheduleRetry(_ action: @escaping @MainActor @Sendable (PsstPTTWalkieTalkie) async -> Void) {
        guard !isStopped, retryTask == nil else { return }
        let delay = backoff.nextDelay()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !isStopped else { return }
            retryTask = nil
            await action(self)
        }
    }

    /// PSST (R-2701-IOS2 B): the media is up.
    private func markConnected() {
        guard connection == .connecting else { return }
        connection = .connected
        connectFailure = nil
        let running = attempt
        attempt = nil
        running?.succeeded()
        connectPolicy.connected()
        backoff.reset()
        PsstPTTSystemChannel.shared.setConnected(true)
        if pendingSystemTransmit {
            pendingSystemTransmit = false
            if PsstPTTSystemChannel.shared.isTransmitting {
                sendFailure = nil
                apply(floorControl.press(now: .now))
            }
        }
    }

    /// PSST (R-2701-IOS2 B): the system channel was joined after the media session started; a session that activated the
    /// audio session itself is made again, so that the PushToTalk framework owns the audio.
    func systemChannelChanged() {
        guard sessionActivatesAudio, usesSystemChannel, callSession != nil else { return }
        mediaLost("the system channel now owns the audio session", isFailure: false)
        retryTask?.cancel()
        retryTask = nil
        Task { [weak self] in await self?.ensureConnected() }
    }

    /// Shows the failure in the bar and releases everything but the PTT room membership.
    private func fail(_ failure: PsstPTTConnectFailure) {
        guard !isStopped else { return }
        let usedSystemChannel = usesSystemChannel
        stop(leavesRoom: false)
        connectFailure = failure
        connection = .failed
        if usedSystemChannel {
            PsstPTTSystemChannel.shared.leave()
        }
    }

    func stop(leavesRoom: Bool) {
        guard !isStopped else { return }
        apply(floorControl.reset(now: .now))
        isStopped = true
        recorder.discard()
        retryTask?.cancel()
        retryTask = nil
        pendingSystemTransmit = false
        callSession?.onEvent = nil
        callSession?.stop()
        callSession = nil
        floorSubscription?.cancel()
        floorSubscription = nil
        cancellables.removeAll()
        tickTask?.cancel()
        monitorTask?.cancel()
        let running = attempt
        attempt = nil
        running?.cancel()
        connection = .disconnected
        floorStatus = .idle
        speakerName = nil
        if usesSystemChannel {
            PsstPTTSystemChannel.shared.setRemoteSpeaker(name: nil)
        }
        if leavesRoom {
            let pttRoomID = pttRoomID
            let backend = PsstPTTSDKBackend(clientProxy: userSession.clientProxy)
            let previous = sendChain
            // After the last release went out.
            Task {
                await previous?.value
                _ = await backend.leaveRoom(pttRoomID)
            }
        }
    }

    // MARK: Button

    func pressBegan() {
        guard connection == .connected, !isInAppPressed else { return }
        isInAppPressed = true
        sendFailure = nil
        if usesSystemChannel, PsstPTTSystemChannel.shared.requestBeginTransmitting() {
            isAwaitingSystemBegin = true // the floor follows in systemDidBeginTransmitting
        } else {
            apply(floorControl.press(now: .now))
        }
    }

    func pressEnded() {
        guard isInAppPressed else { return }
        isInAppPressed = false
        if usesSystemChannel, PsstPTTSystemChannel.shared.isTransmitting {
            PsstPTTSystemChannel.shared.stopTransmitting() // the floor follows in systemDidEndTransmitting
        } else if !isAwaitingSystemBegin {
            apply(floorControl.release(now: .now))
        }
    }

    func systemDidBeginTransmitting() {
        let isFromInAppButton = isAwaitingSystemBegin
        isAwaitingSystemBegin = false
        guard connection == .connected else {
            guard connection == .connecting, !isStopped else {
                callSession?.play(.busy)
                PsstPTTSystemChannel.shared.stopTransmitting()
                return
            }
            // PSST (R-2701-IOS2 B): begun from the lock screen while the media reconnects (the app was suspended): the
            // floor follows once it is up (markConnected), unless that takes too long.
            pendingSystemTransmit = true
            pendingSystemTransmitCount += 1
            let count = pendingSystemTransmitCount
            Task { [weak self] in await self?.ensureConnected(now: true) }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard let self, pendingSystemTransmit, pendingSystemTransmitCount == count else { return }
                pendingSystemTransmit = false
                MXLog.warning("PSST PTT: the media did not reconnect in time for a transmission")
                callSession?.play(.busy)
                PsstPTTSystemChannel.shared.stopTransmitting()
            }
            return
        }
        sendFailure = nil
        apply(floorControl.press(now: .now))
        // The in-app button was let go before the system began.
        if isFromInAppButton, !isInAppPressed, PsstPTTSystemChannel.shared.isTransmitting {
            PsstPTTSystemChannel.shared.stopTransmitting()
        }
    }

    func systemDidEndTransmitting() {
        isAwaitingSystemBegin = false
        pendingSystemTransmit = false
        apply(floorControl.release(now: .now))
    }

    func dismissSendFailure() {
        sendFailure = nil
    }

    func systemFailedToBeginTransmitting() {
        isAwaitingSystemBegin = false
        callSession?.play(.busy)
    }

    // MARK: Private

    private func observe(_ room: JoinedRoomProxyProtocol) {
        room.subscribeToRoomInfoUpdates()
        room.infoPublisher
            .map(\.activeRoomCallParticipants)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] participants in
                self?.participantsChanged(participants)
            }
            .store(in: &cancellables)

        floorSubscription = (room as? PsstRoomKeyedStateAccess)?
            .psstSubscribeToMessageLikeEvents(eventType: PsstPTTEventType.floor) { [weak self] _, senderID, timestamp, contentJSON in
                guard let event = PsstPTTFloorEvent(json: contentJSON) else { return }
                let input = PsstPTTFloorInput(senderID: senderID, timestamp: timestamp, event: event)
                Task { @MainActor in self?.receive(input) }
            }

        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                apply(floorControl.tick(now: .now))
            }
        }
    }

    private func receive(_ input: PsstPTTFloorInput) {
        guard !isStopped else { return }
        apply(floorControl.receive(input, now: .now))
    }

    private func participantsChanged(_ participants: [String]) {
        guard !isStopped else { return }
        connectedCount = Set(participants).count
        connectedUserIDs = participants
        if isLoaded, connection == .connecting, participants.contains(userSession.clientProxy.userID) {
            markConnected()
        }
        apply(floorControl.updateParticipants(Set(participants), now: .now))
    }

    private func handle(_ event: PsstPTTMediaEvent) {
        switch event {
        case .loaded:
            isLoaded = true
            // Nothing is sent before a press (or, after a reconnect, the transmission goes on).
            callSession?.setMicrophoneEnabled(isMicrophoneOn)
            if callSession?.engine == .native {
                // PSST (R-2701-IOS2 B): joined and the media is up — no page to wait for.
                markConnected()
            }
            if let pttRoom {
                participantsChanged(pttRoom.infoPublisher.value.activeRoomCallParticipants)
            }
        case .microphoneChanged(let isEnabled):
            if isEnabled, !floorControl.isTransmitting {
                callSession?.setMicrophoneEnabled(false)
            }
        case .ended:
            // PSST (R-2701-IOS2 B): reconnected, never a disconnect (the page hangs up when the app was suspended).
            mediaLost("Element Call ended the walkie-talkie session")
        case .mediaLost(let reason):
            mediaLost(reason)
        case .recording(let file):
            recordingFinished(file)
        }
    }

    private func apply(_ effects: [PsstPTTFloorEffect]) {
        for effect in effects {
            switch effect {
            case .sendTake(let seq):
                send(.take(seq))
            case .sendRelease(let seq):
                send(.release(seq))
            case .setMicrophone(let isEnabled):
                microphoneChanged(isEnabled)
            case .playTone(let tone):
                // With a system channel the system plays its own talk / receive sounds (Apple's rule).
                if tone == .busy || !usesSystemChannel {
                    callSession?.play(tone)
                }
            case .wake:
                // PSST (R-2701-IOS B): the wake push follows the first copy of the take that went out (delivered(_:)).
                break
            case .scheduleAutoRelease(let seq, let delay):
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self, !isStopped else { return }
                    apply(floorControl.autoReleaseFired(seq: seq, now: .now))
                }
            case .transmissionDenied:
                if PsstPTTSystemChannel.shared.isTransmitting {
                    PsstPTTSystemChannel.shared.stopTransmitting()
                }
            }
        }
        updateFloorStatus()
    }

    private func updateFloorStatus() {
        let status = floorControl.status
        guard status != floorStatus else { return }
        floorStatus = status
        // PSST (R-2701-IOS A): one log line per received talk (what arrived, how loud).
        if case .speaking = status {
            if receptionWindow == nil {
                receptionWindow = TalkWindow(start: callSession?.pageStats, startedAt: .now)
            }
        } else if let receptionWindow {
            MXLog.info(talkSummary(sending: false, window: receptionWindow))
            self.receptionWindow = nil
        }
        if case .speaking(let userID) = status {
            speakerName = Self.displayName(of: userID)
            if usesSystemChannel {
                PsstPTTSystemChannel.shared.setRemoteSpeaker(name: speakerName)
            }
        } else {
            speakerName = nil
            if usesSystemChannel, status == .idle {
                PsstPTTSystemChannel.shared.setRemoteSpeaker(name: nil)
            }
        }
    }

    /// Floor events go out in order (a release never overtakes its take). PSST (R-2701-IOS B): each one twice — as a
    /// plain (unencrypted) event, which no device verification can block, and as before as an encrypted one, best
    /// effort. See PsstPTTFloorDelivery.
    private func send(_ event: PsstPTTFloorEvent) {
        let previous = sendChain
        let room = pttRoom as? PsstRoomStateAccess
        let session = PsstPTTService.serverSession(userID: userSession.clientProxy.userID)
        let pttRoomID = pttRoomID
        sendChain = Task {
            await previous?.value
            let plain = Task {
                let errorText = await Self.sendPlain(event, roomID: pttRoomID, session: session)
                delivered(event, channel: .plain, errorText: errorText)
            }
            var encryptedError: String?
            if let room {
                if case .failure(let error) = await room.psstSendMessageEvent(eventType: PsstPTTEventType.floor, contentJSON: event.json) {
                    encryptedError = Self.errorText(error)
                }
            } else {
                encryptedError = "PTT room not available"
            }
            delivered(event, channel: .encrypted, errorText: encryptedError)
            await plain.value
        }
    }

    /// `PUT /send` of the floor event as is (unencrypted); nil when it went out, else why not. One retry after a 429.
    private static func sendPlain(_ event: PsstPTTFloorEvent, roomID: String, session: PsstPTTServerSession?) async -> String? {
        guard let session else { return "no server session" }
        let transactionID = "psst-ptt-\(UUID().uuidString)"
        guard let request = PsstPTTServerRequests.sendEvent(session, roomID: roomID, eventType: PsstPTTEventType.floor,
                                                            transactionID: transactionID, contentJSON: event.json) else {
            return "bad request"
        }
        for attempt in 0..<2 {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status == 200 {
                    return nil
                }
                if status == 429, attempt == 0 {
                    let delay = PsstPTTServerRequests.retryAfter(data: data, retryAfterHeader: http?.value(forHTTPHeaderField: "Retry-After"))
                    try? await Task.sleep(for: .seconds(delay))
                    continue // the same transaction ID: the server sends it once
                }
                return "HTTP \(status) \(String(decoding: data.prefix(200), as: UTF8.self))"
            } catch {
                return error.localizedDescription
            }
        }
        return "rate limited"
    }

    /// One copy of a floor event went out or failed.
    private func delivered(_ event: PsstPTTFloorEvent, channel: PsstPTTFloorDelivery.Channel, errorText: String?) {
        if let errorText {
            MXLog.warning("PSST PTT: the \(channel.rawValue) copy of the floor \(event.action.rawValue) failed: \(errorText)")
        } else if channel == .encrypted, sawUnsignedDeviceError {
            // Encrypted messages go out again: the unverified devices are gone (or verified).
            sawUnsignedDeviceError = false
            unsignedErrorDeviceIDs = []
            hasUnsignedDevices = auditFoundUnsignedDevices
        }
        for effect in floorDelivery.record(event, channel: channel, errorText: errorText) {
            switch effect {
            case .wake:
                // Once the take went out, so the woken devices find it when they sync.
                PsstPTTService.shared.wake(roomID: pttRoomID)
            case .takeFailed(_, let text):
                takeFailed(event, errorText: text)
            case .ownUnsignedDevices(let text):
                ownUnsignedDevicesReported(text)
            }
        }
    }

    /// PSST (R-2701-UX QA, Q4): a take that didn't go out is never silent — nobody hears this device, so the
    /// transmission stops at once and the bar / walkie room screen show why. PSST (R-2701-IOS B): only when neither
    /// copy went out; the reason shown is the plain copy's.
    private func takeFailed(_ event: PsstPTTFloorEvent, errorText: String) {
        guard event.action == .take, !isStopped else { return }
        sendFailure = floorDelivery.sendFailure(takeFailedText: errorText)
        apply(floorControl.takeFailed(seq: event.seq, now: .now))
    }

    // MARK: PSST (R-2701-IOS B): the own unverified devices

    private func ownUnsignedDevicesReported(_ errorText: String) {
        unsignedErrorDeviceIDs.formUnion(PsstPTTOwnDevices.unsignedDeviceIDs(inErrorText: errorText, ownUserID: userSession.clientProxy.userID))
        sawUnsignedDeviceError = true
        hasUnsignedDevices = true
    }

    /// Looks for own devices that would block encrypted messages (at connect; again from the device list).
    func auditOwnDevices() async {
        let result = await PsstPTTOwnDevicesLoader.load(clientProxy: userSession.clientProxy, errorDeviceIDs: unsignedErrorDeviceIDs)
        ownDevicesAudited(result)
    }

    func ownDevicesAudited(_ result: PsstPTTOwnDevicesLoader.Result) {
        guard !isStopped, result.isLoaded else { return }
        auditFoundUnsignedDevices = !result.blocking.isEmpty
        hasUnsignedDevices = sawUnsignedDeviceError || auditFoundUnsignedDevices
    }

    // MARK: PSST (R-2701-IOS A): audio

    /// The PushToTalk framework activated / deactivated the audio session. PSST (R-2701-IOS2 B): the native session
    /// starts / stops its audio engine with it (MatrixRTCCall.startAudio / stopAudio), the recorder follows it, and an
    /// activation with no media (a wake push) connects the media at once.
    func audioSessionChanged(activated: Bool) {
        nativeDiagnostics.noteAudioSession(activated: activated, at: .now)
        guard !isStopped else { return }
        guard activated else {
            callSession?.audioSessionChanged(activated: false)
            applyRecording(recordingGate.audioSessionChanged(isActive: false))
            return
        }
        let audioSession = AVAudioSession.sharedInstance()
        let outputs = audioSession.currentRoute.outputs.map(\.portType.rawValue)
        if PsstPTTAudioRoute.shouldUseSpeaker(outputPortTypes: outputs) {
            do {
                try audioSession.overrideOutputAudioPort(.speaker)
                nativeDiagnostics.speakerOverrides += 1
                MXLog.info("PSST PTT: the walkie-talkie played on the earpiece, switched to the loudspeaker")
            } catch {
                MXLog.warning("PSST PTT: could not switch to the loudspeaker: \(error.localizedDescription)")
            }
        }
        ensureMicrophoneCapture()
        callSession?.audioSessionChanged(activated: true)
        applyRecording(recordingGate.audioSessionChanged(isActive: true))
        if callSession == nil {
            Task { [weak self] in await self?.ensureConnected(now: true) }
        }
    }

    private func ensureMicrophoneCapture() {
        guard isMicrophoneOn, callSession?.ensureMicrophoneCaptureActive() == true else { return }
        nativeDiagnostics.captureReactivations += 1
        MXLog.warning("PSST PTT: WebKit had muted the microphone capture while transmitting; set it back to active")
    }

    /// Every second while connected: keeps the capture on during a transmission and notes the loudest levels.
    private func startMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !isStopped else { return }
                ensureMicrophoneCapture()
                if let level = callSession?.outboundLevel, var window = transmissionWindow {
                    window.maxLevel = max(window.maxLevel, level)
                    transmissionWindow = window
                }
                if let level = callSession?.inboundLevel, var window = receptionWindow {
                    window.maxLevel = max(window.maxLevel, level)
                    receptionWindow = window
                }
            }
        }
    }

    /// The floor turned the microphone on / off: PSST (R-2701-IOS D) the recording follows it.
    private func microphoneChanged(_ isEnabled: Bool) {
        let wasOn = isMicrophoneOn
        isMicrophoneOn = isEnabled
        if isEnabled, !wasOn {
            callSession?.setMicrophoneEnabled(true)
            transmissionWindow = TalkWindow(start: callSession?.pageStats, startedAt: .now)
            if parentIsEncrypted {
                recordingID += 1
                recordingStarts[recordingID] = .now
                if let callSession, callSession.recordsTransmissions {
                    pageRecordingIDs.insert(recordingID)
                    callSession.startRecording(id: recordingID)
                } else {
                    // PSST (R-2701-IOS2 B): no page — the app records, once the system activated the audio session
                    // (it may be active already, e.g. right after somebody else talked; without a system channel
                    // nothing waits for it).
                    let isAudioActive = usesSystemChannel ? PsstPTTSystemChannel.shared.isAudioActive : true
                    applyRecording(recordingGate.audioSessionChanged(isActive: isAudioActive))
                    applyRecording(recordingGate.transmissionBegan(id: recordingID))
                }
            }
        } else if !isEnabled, wasOn {
            // The recorder stops first, so it ends with the last word, not with the muted track.
            if pageRecordingIDs.remove(recordingID) != nil {
                callSession?.stopRecording(id: recordingID)
            } else {
                applyRecording(recordingGate.transmissionEnded())
            }
            callSession?.setMicrophoneEnabled(false)
            if let transmissionWindow {
                MXLog.info(talkSummary(sending: true, window: transmissionWindow))
            }
            transmissionWindow = nil
        } else {
            callSession?.setMicrophoneEnabled(isEnabled)
        }
    }

    /// One log line per transmission / received talk, from the page's reports or the native session's statistics.
    private func talkSummary(sending: Bool, window: TalkWindow) -> String {
        if callSession?.engine == .native {
            return PsstPTTTransmissionSummary.nativeLine(sending: sending, duration: Date.now.timeIntervalSince(window.startedAt),
                                                         maxLevel: window.maxLevel, stats: callSession?.nativeStats)
        }
        return PsstPTTTransmissionSummary.line(sending: sending, start: window.start, end: callSession?.pageStats, maxLevel: window.maxLevel)
    }

    // MARK: PSST (R-2701-IOS D): the transmission as a voice message

    private func recordingFinished(_ file: PsstWalkieRecording.PageFile) {
        let started = recordingStarts.removeValue(forKey: file.id) ?? .now
        pageRecordingIDs.remove(file.id)
        guard file.error == nil, let data = file.data else {
            nativeDiagnostics.lastRecordingError = file.error ?? "no data"
            MXLog.warning("PSST PTT: the transmission was not recorded: \(file.error ?? "no data")")
            return
        }
        // PSST (R-2701-IOS2 B): no minimum length any more; the page's own duration is not trusted (the length comes
        // from the decoded samples in the conversion).
        let baseName = PsstWalkieRecording.baseName(date: started, seq: file.id)
        let fileExtension = file.fileExtension
        let parentRoomID = parentRoomID
        let clientProxy = userSession.clientProxy
        Task { [weak self] in
            let outcome = await PsstPTTRecordingSender.send(data: data, fileExtension: fileExtension, baseName: baseName,
                                                            parentRoomID: parentRoomID, clientProxy: clientProxy)
            self?.recordingDelivered(outcome)
        }
    }

    /// PSST (R-2701-IOS2 B): the native recorder starts / finishes as the gate says.
    private func applyRecording(_ effects: [PsstPTTRecordingGate.Effect]) {
        for effect in effects {
            switch effect {
            case .start(let id):
                if let error = recorder.start(id: id) {
                    nativeDiagnostics.lastRecordingError = error
                    MXLog.warning("PSST PTT: the transmission could not be recorded: \(error)")
                }
            case .finish(let id):
                guard let finished = recorder.finish(id: id) else { continue }
                let started = recordingStarts.removeValue(forKey: id) ?? finished.startedAt
                let baseName = PsstWalkieRecording.baseName(date: started, seq: id)
                let parentRoomID = parentRoomID
                let clientProxy = userSession.clientProxy
                let fileURL = finished.url
                Task { [weak self] in
                    let outcome = await PsstPTTRecordingSender.send(fileURL: fileURL, baseName: baseName,
                                                                    parentRoomID: parentRoomID, clientProxy: clientProxy)
                    self?.recordingDelivered(outcome)
                }
            }
        }
    }

    private func recordingDelivered(_ outcome: PsstPTTRecordingSender.Outcome) {
        switch outcome {
        case .sent:
            nativeDiagnostics.recordingsSent += 1
        case .discarded:
            nativeDiagnostics.recordingsDiscarded += 1
        case .failed(let reason):
            nativeDiagnostics.lastRecordingError = reason
            MXLog.error("PSST PTT: the transmission was not saved in the chat: \(reason)")
        }
    }

    // MARK: PSST (R-2701-IOS A): diagnostics

    func diagnosticsReport() -> PsstPTTDiagnosticsReport {
        var native = nativeDiagnostics
        switch AVAudioApplication.shared.recordPermission {
        case .granted: native.microphonePermission = .granted
        case .denied: native.microphonePermission = .denied
        case .undetermined: native.microphonePermission = .undetermined
        @unknown default: native.microphonePermission = .unknown
        }
        native.webCaptureState = callSession?.microphoneCaptureStateText ?? "no session"
        native.engine = callSession?.engine.rawValue ?? PsstPTTEngine.current().rawValue
        native.nativeRecorder = recorder.stateText
        native.usesSystemChannel = usesSystemChannel
        let route = AVAudioSession.sharedInstance().currentRoute
        native.outputs = route.outputs.map(\.portType.rawValue)
        native.inputs = route.inputs.map(\.portType.rawValue)
        switch UIApplication.shared.applicationState {
        case .active: native.appState = "active"
        case .inactive: native.appState = "inactive"
        case .background: native.appState = "background"
        @unknown default: native.appState = "unknown"
        }
        native.connection = String(describing: connection)
        native.floor = String(describing: floorStatus)
        native.plainSent = floorDelivery.plainSent
        native.plainFailed = floorDelivery.plainFailed
        native.encryptedSent = floorDelivery.encryptedSent
        native.encryptedFailed = floorDelivery.encryptedFailed
        native.lastFloorError = floorDelivery.lastError
        // PSST (R-2701-IOS2 B): the native session's statistics (or, while it reconnects, that it is not connected).
        var nativeStats = callSession?.nativeStats
        if callSession == nil, PsstPTTEngine.current() == .native {
            nativeStats = PsstPTTNativeStats(time: .now, status: "not connected", reconnects: reconnectCount)
        }
        return PsstPTTDiagnosticsReport(native: native, current: callSession?.pageStats, previous: callSession?.previousPageStats,
                                        now: .now, nativeStats: nativeStats)
    }

    /// The SDK error's message and debug details (VerifiedUserHasUnsignedDevice lists the users there).
    private static func errorText(_ error: RoomProxyError) -> String {
        if case .sdkError(let sdkError) = error, let clientError = sdkError as? ClientError,
           case .Generic(let message, let details) = clientError {
            return [message, details].compactMap { $0 }.joined(separator: " ")
        }
        return String(describing: error)
    }

    /// Display names for the floor and for wake pushes answered without the session (custom contact names first).
    private func cacheNames() async {
        guard case .joined(let parent) = await userSession.clientProxy.roomForIdentifier(parentRoomID) else { return }
        parentIsEncrypted = parent.infoPublisher.value.isEncrypted
        if parent.membersPublisher.value.isEmpty {
            await parent.updateMembers()
        }
        for member in parent.membersPublisher.value {
            if let name = member.displayName, !name.isEmpty {
                PsstPTTNameCache.shared.set(PsstNicknameStore.shared.nickname(for: member.userID) ?? name, for: member.userID)
            }
        }
    }

    static func displayName(of userID: String) -> String {
        if let nickname = PsstNicknameStore.shared.nickname(for: userID) {
            return nickname
        }
        if let name = PsstPTTNameCache.shared.name(for: userID) {
            return name
        }
        let localpart = userID.dropFirst().split(separator: ":").first.map(String.init)
        return localpart ?? userID
    }
}

// MARK: - The bar in a group / channel

@MainActor
final class PsstPTTRoomBar: ObservableObject {
    /// Set while the walkie-talkie of this room is on.
    @Published private(set) var model: PsstPTTBarModel?
    /// PSST (R-2701-UX A5): may turn the walkie-talkie on (PL ≥ 50; not offered in DMs).
    let canEnable: Bool
    var roomID: String { roomProxy.id }

    private let roomProxy: JoinedRoomProxyProtocol
    private var pttRoomID: String?
    private var stateSubscription: TaskHandle?
    private var cancellables = Set<AnyCancellable>()
    private var activeCancellables = Set<AnyCancellable>()

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
        let info = roomProxy.infoPublisher.value
        canEnable = !info.isDirect
            && (info.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstPTTEventType.parent)) ?? false)
        Task { await load() }
    }

    func stop() {
        stateSubscription?.cancel()
        stateSubscription = nil
        cancellables.removeAll()
        activeCancellables.removeAll()
    }

    private func load() async {
        guard let room = roomProxy as? PsstRoomStateAccess else { return }
        apply(PsstPTTParentState(json: await PsstRoomsState.read(PsstPTTEventType.parent, room: room)))
        stateSubscription = room.psstSubscribeToStateEvents(eventType: PsstPTTEventType.parent) { [weak self] contentJSON, _ in
            Task { @MainActor in self?.apply(PsstPTTParentState(json: contentJSON)) }
        }
        PsstPTTService.shared.$active
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                self?.bind(active)
            }
            .store(in: &cancellables)
    }

    private func apply(_ state: PsstPTTParentState?) {
        guard let pttRoomID = state?.activeRoomID else {
            self.pttRoomID = nil
            model = nil
            // Turned off by an admin (not merely unknown while offline): PSST (R-2701-UX A0.4) the PTT room is left too.
            if state != nil {
                PsstPTTService.shared.leavePTTRoom(parentRoomID: roomProxy.id)
            }
            return
        }
        PsstPTTRoomRegistry.shared.markPTTRoom(pttRoomID, parentRoomID: roomProxy.id)
        guard pttRoomID != self.pttRoomID || model == nil else { return }
        self.pttRoomID = pttRoomID
        let model = PsstPTTBarModel()
        let parentRoomID = roomProxy.id
        let parentName = roomProxy.infoPublisher.value.displayName ?? pttTr("ptt_title")
        model.onConnect = {
            Task { await PsstPTTService.shared.connect(pttRoomID: pttRoomID, parentRoomID: parentRoomID, parentName: parentName) }
        }
        model.onDisconnect = { PsstPTTService.shared.disconnect() }
        model.onPressBegan = { PsstPTTService.shared.active?.pressBegan() }
        model.onPressEnded = { PsstPTTService.shared.active?.pressEnded() }
        model.onDismissSendFailure = { PsstPTTService.shared.active?.dismissSendFailure() }
        model.onShowUnsignedDevices = { PsstPTTSheets.showUnsignedDevices() }
        self.model = model
        bind(PsstPTTService.shared.active)
        Task { await loadParticipantCount(pttRoomID: pttRoomID) }
    }

    /// Mirrors the connected walkie-talkie into the bar when it is this room's.
    private func bind(_ active: PsstPTTWalkieTalkie?) {
        activeCancellables.removeAll()
        guard let model else { return }
        guard let active, active.pttRoomID == pttRoomID else {
            model.connection = .disconnected
            model.floor = .idle
            model.speakerName = nil
            model.sendFailure = nil
            model.hasUnsignedDevices = false
            return
        }
        active.$hasUnsignedDevices.sink { [weak model] in model?.hasUnsignedDevices = $0 }.store(in: &activeCancellables)
        active.$connection.sink { [weak model] in model?.connection = $0 }.store(in: &activeCancellables)
        active.$floorStatus.sink { [weak model] in model?.floor = $0 }.store(in: &activeCancellables)
        active.$speakerName.sink { [weak model] in model?.speakerName = $0 }.store(in: &activeCancellables)
        active.$connectedCount.sink { [weak model] in model?.connectedCount = $0 }.store(in: &activeCancellables)
        active.$sendFailure.sink { [weak model] in model?.sendFailure = $0 }.store(in: &activeCancellables)
    }

    /// How many are connected, when this device has joined the PTT room before (otherwise unknown).
    private func loadParticipantCount(pttRoomID: String) async {
        guard PsstPTTService.shared.active?.pttRoomID != pttRoomID,
              let clientProxy = PsstPTTService.shared.userSession?.clientProxy else {
            return
        }
        if case .joined(let room) = await clientProxy.roomForIdentifier(pttRoomID) {
            model?.connectedCount = Set(room.infoPublisher.value.activeRoomCallParticipants).count
        }
    }
}

struct PsstPTTRoomBarHost: View {
    @ObservedObject var bar: PsstPTTRoomBar

    var body: some View {
        if let model = bar.model {
            PsstPTTBar(model: model)
        }
    }
}

// MARK: - Room details (admins)

@MainActor
final class PsstPTTDetailsModel: ObservableObject {
    @Published private(set) var settings: PsstPTTSettingsModel?

    private let roomProxy: JoinedRoomProxyProtocol

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
        let info = roomProxy.infoPublisher.value
        let isAdmin = info.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstPTTEventType.parent)) ?? false
        guard !info.isDirect, !info.isSpace, isAdmin else { return }
        Task { await load() }
    }

    private func load() async {
        guard let room = roomProxy as? PsstRoomStateAccess else { return }
        let state = PsstPTTParentState(json: await PsstRoomsState.read(PsstPTTEventType.parent, room: room))
        let model = PsstPTTSettingsModel(isEnabled: state?.activeRoomID != nil)
        let parentRoomID = roomProxy.id
        model.setEnabled = { isEnabled in
            guard let backend = PsstPTTService.shared.backend else { return false }
            if isEnabled {
                if case .success = await PsstPTTFlows.enable(parentRoomID: parentRoomID, backend: backend) {
                    return true
                }
                return false
            }
            return await PsstPTTFlows.disable(parentRoomID: parentRoomID, backend: backend)
        }
        settings = model
    }
}

struct PsstPTTDetailsSection: View {
    @ObservedObject var model: PsstPTTDetailsModel

    var body: some View {
        if let settings = model.settings {
            PsstPTTSettingsSection(model: settings)
        }
    }
}

// MARK: - Hiding PTT rooms

nonisolated enum PsstPTTRoomClassifier {
    /// Reads the create type of a room not seen before; a PTT room then disappears from every list.
    static func classifyIfNeeded(_ room: Room) {
        let roomID = room.id()
        guard PsstPTTRoomRegistry.shared.needsClassification(roomID) else { return }
        Task.detached(priority: .utility) {
            guard let create = try? await room.stateEvents(eventType: stateEventTypeFromString(s: "m.room.create")).first else {
                return // not in the local store yet: try again with the next update
            }
            PsstPTTRoomRegistry.shared.classify(roomID, createContentJSON: create.contentJson)
        }
    }
}
