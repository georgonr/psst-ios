//
// PSST (R-2701 F): Vysielačka (walkie-talkie) — the Matrix SDK side.
//
// All codecs, the floor state machine, the flows, the registry of hidden PTT rooms and the views live in
// Components/PsstPTT (tested with `swift test`). This file connects them to the app:
//   PsstPTTSDKBackend      parent state, PTT room creation (raw createRoom), join, silent push rule, leave
//   PsstPTTService         the account's walkie-talkie: one connection at a time, the system channel, wake / token calls
//   PsstPTTWalkieTalkie    one connected walkie-talkie: floor events, RTC participants, the Element Call session, tones
//   PsstPTTRoomBar         the „Vysielačka“ bar of a group / channel whose walkie-talkie is on
//   PsstPTTDetailsModel    the admin toggle in the room details
//   PsstPTTRoomClassifier  marks PTT rooms (create type eu.macet.psst.ptt) so every room list hides them
// See DECISIONS R-2701 F.
//

import Combine
import Foundation
import MatrixRustSDK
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

    private init() { }

    /// Called at launch (AppDelegate): Apple wants the channel manager as early as possible.
    func startSystemChannel() {
        PsstPTTSystemChannel.shared.delegate = self
        PsstPTTSystemChannel.shared.start()
    }

    /// Called by ChatsTabFlowCoordinator once the session is up.
    func register(userSession: UserSessionProtocol, window: @escaping () -> UIWindow?) {
        if let current = self.userSession, current.clientProxy.userID != userSession.clientProxy.userID {
            disconnect()
        }
        self.userSession = userSession
        self.window = window
        callCancellable = userSession.elementCallService.ongoingCallRoomIDPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] roomID in
                guard roomID != nil, self?.active != nil else { return }
                MXLog.info("PSST PTT: a call started, leaving the walkie-talkie")
                self?.disconnect()
            }
        if let pendingWakeRoomID {
            self.pendingWakeRoomID = nil
            Task { await resume(pttRoomID: pendingWakeRoomID) }
        } else if let restored = PsstPTTSystemChannel.shared.joinedRoomID, active == nil {
            // The system kept the channel across a relaunch: reconnect the session behind it.
            Task { await resume(pttRoomID: restored) }
        }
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
        await walkieTalkie.start(joinsSystemChannel: true)
    }

    /// „Odpojiť“: hang up and leave the system channel. PSST (R-2701-UX A0.4): the PTT room membership is kept, so the
    /// „Vysielačka“ tab can show who is connected and who speaks; see ``leavePTTRoom(parentRoomID:)``.
    func disconnect() {
        guard let active else { return }
        self.active = nil
        active.stop(leavesRoom: false)
        unregisterToken(roomID: active.pttRoomID)
        if PsstPTTSystemChannel.shared.joinedRoomID == active.pttRoomID {
            PsstPTTSystemChannel.shared.leave()
        }
    }

    /// A wake push or a restored system channel: reconnect the session of a walkie-talkie joined before.
    private func resume(pttRoomID: String) async {
        guard let userSession else {
            pendingWakeRoomID = pttRoomID
            return
        }
        if let active, active.pttRoomID == pttRoomID, active.connection != .failed {
            await active.ensureConnected()
            return
        }
        guard let backend,
              let parent = PsstPTTRoomState(json: await backend.readState(roomID: pttRoomID, eventType: PsstPTTEventType.room)) else {
            MXLog.warning("PSST PTT: cannot resume \(pttRoomID), its parent is unknown")
            return
        }
        var parentName = pttTr("ptt_title")
        if case .joined(let proxy) = await userSession.clientProxy.roomForIdentifier(parent.parentRoomID),
           let name = proxy.infoPublisher.value.displayName {
            parentName = name
        }
        active?.stop(leavesRoom: false)
        let walkieTalkie = PsstPTTWalkieTalkie(pttRoomID: pttRoomID, parentRoomID: parent.parentRoomID, parentName: parentName,
                                               userSession: userSession, window: window)
        active = walkieTalkie
        await walkieTalkie.start(joinsSystemChannel: false)
    }

    /// PSST (R-2701-UX A0.4): the PTT room is left only when the parent is left or its walkie-talkie is turned off.
    func leavePTTRoom(parentRoomID: String) {
        if active?.parentRoomID == parentRoomID {
            disconnect()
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
        active.stop(leavesRoom: false)
        unregisterToken(roomID: roomID)
        self.active = nil
    }

    func systemChannelReceivedWake(roomID: String, senderID: String?) {
        Task { await resume(pttRoomID: roomID) }
    }

    func systemChannelReceivedToken(_ token: Data, roomID: String) {
        registerToken(token, roomID: roomID)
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

    private let userSession: UserSessionProtocol
    private let window: (() -> UIWindow?)?
    private let floorControl: PsstPTTFloor
    private var pttRoom: JoinedRoomProxyProtocol?
    private var callSession: PsstPTTCallSession?
    private var floorSubscription: TaskHandle?
    private var cancellables = Set<AnyCancellable>()
    private var sendChain: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var connectTimeout: Task<Void, Never>?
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
    }

    private var usesSystemChannel: Bool {
        PsstPTTSystemChannel.shared.joinedRoomID == pttRoomID
    }

    // MARK: Lifecycle

    func start(joinsSystemChannel: Bool) async {
        connection = .connecting
        let backend = PsstPTTSDKBackend(clientProxy: userSession.clientProxy)
        if let error = await PsstPTTFlows.join(pttRoomID: pttRoomID, parentRoomID: parentRoomID, backend: backend) {
            MXLog.error("PSST PTT: joining the PTT room failed: \(error)")
            fail()
            return
        }
        guard !isStopped else { return }
        guard case .joined(let room) = await userSession.clientProxy.roomForIdentifier(pttRoomID) else {
            fail()
            return
        }
        pttRoom = room
        await cacheNames()
        observe(room)
        if joinsSystemChannel, PsstPTTSystemChannel.shared.isAvailable {
            PsstPTTSystemChannel.shared.join(roomID: pttRoomID, name: pttTr("ptt_channel_name", parentName))
        }
        await ensureConnected()
    }

    /// Starts the Element Call session if it isn't running.
    func ensureConnected() async {
        guard !isStopped, callSession == nil, let pttRoom else { return }
        guard let session = PsstPTTCallSession(roomProxy: pttRoom, clientProxy: userSession.clientProxy,
                                               elementCallBaseURL: userSession.userSettings.app.elementCallBaseURLOverride
                                                   ?? userSession.userSettings.app.elementCallBaseURL) else {
            fail()
            return
        }
        callSession = session
        isLoaded = false
        connection = .connecting
        PsstPTTSystemChannel.shared.setConnected(false)
        session.onEvent = { [weak self] event in
            self?.handle(event)
        }
        guard await session.start(in: window?()) else {
            fail()
            return
        }
        connectTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, connection == .connecting else { return }
            MXLog.error("PSST PTT: the walkie-talkie session didn't connect in time")
            fail()
        }
    }

    /// Shows the failure in the bar and releases everything but the PTT room membership.
    private func fail() {
        guard !isStopped else { return }
        let usedSystemChannel = usesSystemChannel
        stop(leavesRoom: false)
        connection = .failed
        if usedSystemChannel {
            PsstPTTSystemChannel.shared.leave()
        }
    }

    func stop(leavesRoom: Bool) {
        guard !isStopped else { return }
        isStopped = true
        apply(floorControl.reset(now: .now))
        callSession?.stop()
        callSession = nil
        floorSubscription?.cancel()
        floorSubscription = nil
        cancellables.removeAll()
        tickTask?.cancel()
        connectTimeout?.cancel()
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
            // Begun from the lock screen while the session is still connecting: nobody would hear it.
            callSession?.play(.busy)
            PsstPTTSystemChannel.shared.stopTransmitting()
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
            connection = .connected
            connectTimeout?.cancel()
            PsstPTTSystemChannel.shared.setConnected(true)
        }
        apply(floorControl.updateParticipants(Set(participants), now: .now))
    }

    private func handle(_ event: PsstPTTCallSession.Event) {
        switch event {
        case .loaded:
            isLoaded = true
            callSession?.setMicrophoneEnabled(false) // nothing is sent before a press
            if let pttRoom {
                participantsChanged(pttRoom.infoPublisher.value.activeRoomCallParticipants)
            }
        case .microphoneChanged(let isEnabled):
            if isEnabled, !floorControl.isTransmitting {
                callSession?.setMicrophoneEnabled(false)
            }
        case .ended:
            MXLog.info("PSST PTT: Element Call ended the walkie-talkie session")
            fail()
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
                callSession?.setMicrophoneEnabled(isEnabled)
            case .playTone(let tone):
                // With a system channel the system plays its own talk / receive sounds (Apple's rule).
                if tone == .busy || !usesSystemChannel {
                    callSession?.play(tone)
                }
            case .wake:
                // Once the take went out, so the woken devices find it when they sync.
                let previous = sendChain
                let pttRoomID = pttRoomID
                sendChain = Task {
                    await previous?.value
                    PsstPTTService.shared.wake(roomID: pttRoomID)
                }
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

    /// Floor events go out in order (a release never overtakes its take), as normal encrypted room events.
    private func send(_ event: PsstPTTFloorEvent) {
        let previous = sendChain
        let room = pttRoom as? PsstRoomStateAccess
        sendChain = Task {
            await previous?.value
            guard let room else {
                takeFailed(event, errorText: "PTT room not available")
                return
            }
            if case .failure(let error) = await room.psstSendMessageEvent(eventType: PsstPTTEventType.floor, contentJSON: event.json) {
                MXLog.error("PSST PTT: sending the floor event failed: \(error)")
                takeFailed(event, errorText: Self.errorText(error))
            }
        }
    }

    /// PSST (R-2701-UX QA, Q4): a take that didn't go out is never silent — nobody hears this device, so the
    /// transmission stops at once and the bar / walkie room screen show why (e.g. an unsigned own device).
    private func takeFailed(_ event: PsstPTTFloorEvent, errorText: String) {
        guard event.action == .take, !isStopped else { return }
        sendFailure = PsstPTTSendFailure(errorText: errorText, ownUserID: userSession.clientProxy.userID)
        apply(floorControl.takeFailed(seq: event.seq, now: .now))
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
            return
        }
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
