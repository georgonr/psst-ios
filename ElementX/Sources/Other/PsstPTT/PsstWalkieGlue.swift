//
// PSST (R-2701-UX A): the walkie-talkie as its own feature — the Matrix SDK side of the „Vysielačka“ tab.
//
// Logic, codecs and views live in Components/PsstPTT (WalkieCodec, WalkieList, WalkieFlows, Views/WalkieViews; tested
// with `swift test`). This file connects them to the app:
//   PsstWalkieSDKBackend     createRoom with the exact spec body (raw), m.direct, m.space.child, 1:1 reuse candidates
//   PsstWalkieDirectory      which rooms have a walkie-talkie (eu.macet.psst.ptt / marker), who is connected, who speaks
//   PsstWalkieMonitor        live status of one joined PTT room (RTC memberships + floor events) for the list
//   PsstWalkieRouter         the tab: list, „+ Nová vysielačka“, walkie room screen, „Rozhovor“, the 1:1 entry
//   PsstWalkieRoomController the walkie room screen of one room (connect, talk, switcher, finish setup)
//   PsstWalkieHeaderHost     room header icon (enabled → screen; admin → enable sheet)
//   PsstWalkieProfileSection the „Vysielačka“ button in a contact profile
// See DECISIONS R-2701-UX.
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
final class PsstWalkieSDKBackend: PsstWalkieBackend {
    private let clientProxy: ClientProxyProtocol

    init(clientProxy: ClientProxyProtocol) {
        self.clientProxy = clientProxy
    }

    var ownUserID: String { clientProxy.userID }

    private var serverSession: PsstPTTServerSession? {
        PsstPTTService.serverSession(userID: clientProxy.userID)
    }

    /// The SDK's createRoom can't send custom initial state, so the exact spec body goes out directly; then the room is
    /// awaited in the sync like the SDK path does.
    func createRoom(bodyJSON: String) async -> String? {
        guard let serverSession, let request = PsstPTTServerRequests.createRoom(serverSession, bodyJSON: bodyJSON) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let roomID = PsstPTTServerRequests.roomID(ofCreateRoomResponse: data) else {
                MXLog.error("PSST walkie: createRoom failed with HTTP \(status)")
                return nil
            }
            clientProxy.roomsToAwait.insert(roomID)
            _ = await clientProxy.roomForIdentifier(roomID)
            return roomID
        } catch {
            MXLog.error("PSST walkie: createRoom failed: \(error)")
            return nil
        }
    }

    /// Adds the room to `m.direct` (what the SDK does for its own DMs), so every client shows it as a 1:1 chat.
    func markDirect(roomID: String, userID: String) async -> Bool {
        guard let serverSession,
              let get = PsstPTTServerRequests.accountData(serverSession, userID: clientProxy.userID, type: "m.direct") else {
            return false
        }
        var current: [String: Any]?
        if let (data, response) = try? await URLSession.shared.data(for: get) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                current = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            } else if status != 404 {
                MXLog.warning("PSST walkie: reading m.direct failed with HTTP \(status)")
                return false // never overwrite the list with a partial one
            }
        } else {
            return false
        }
        let updated = PsstWalkieSpecs.directAccountData(current, adding: roomID, for: userID)
        guard let put = PsstPTTServerRequests.setAccountData(serverSession, userID: clientProxy.userID, type: "m.direct",
                                                             contentJSON: PsstJSON.string(updated)) else {
            return false
        }
        let status = (try? await URLSession.shared.data(for: put)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode } ?? 0
        if status != 200 {
            MXLog.warning("PSST walkie: writing m.direct failed with HTTP \(status)")
        }
        return status == 200
    }

    func sendState(roomID: String, eventType: String, stateKey: String, contentJSON: String) async -> Bool {
        guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomKeyedStateAccess else {
            return false
        }
        return await room.psstSendStateEvent(eventType: eventType, stateKey: stateKey, contentJSON: contentJSON)
    }

    /// Joined and invited rooms with the marker kind `direct`, with their joined and invited members.
    func directCandidates(with userID: String) async -> [PsstWalkieList.DirectCandidate] {
        var candidates: [PsstWalkieList.DirectCandidate] = []
        for roomID in PsstWalkieDirectory.shared.roomIDs(withMarker: .direct) {
            switch await clientProxy.roomForIdentifier(roomID) {
            case .joined(let proxy):
                if proxy.membersPublisher.value.isEmpty {
                    await proxy.updateMembers()
                }
                let members = proxy.membersPublisher.value
                    .filter { $0.membership == .join || $0.membership == .invite }
                    .map(\.userID)
                candidates.append(.init(roomID: roomID, marker: PsstWalkieMarker(kind: .direct), memberIDs: members))
            case .invited:
                // Invited by `userID` into a 1:1 walkie-talkie: the inviter is the other member.
                if let summary = clientProxy.roomSummaryForIdentifier(roomID) {
                    candidates.append(.init(roomID: roomID, marker: PsstWalkieMarker(kind: .direct), memberIDs: summary.heroes.map(\.id)))
                }
            default:
                break
            }
        }
        return candidates
    }
}

// MARK: - Directory

/// Which rooms have a walkie-talkie. The custom state types aren't part of the sliding sync, so they are read once per
/// room over the client-server API (then again when stale) and kept on the device.
@MainActor
final class PsstWalkieDirectory {
    static let shared = PsstWalkieDirectory()

    let listModel = PsstWalkieListModel()

    private struct Info: Codable, Equatable {
        var parentJSON: String?
        var markerJSON: String?
        var checkedAt: Date
    }

    private var clientProxy: ClientProxyProtocol?
    private var info: [String: Info] = [:]
    private var monitors: [String: PsstWalkieMonitor] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var refreshTask: Task<Void, Never>?
    private static let staleAfter: TimeInterval = 10 * 60
    /// PSST (R-2701-IOS2): parent room ID → the people who have its walkie-talkie joined on an iPhone (the server's
    /// `/_psst/ptt/members`), refreshed while the tab is visible.
    private var registeredUserIDs: [String: [String]] = [:]

    private init() {
        listModel.displayName = { PsstPTTWalkieTalkie.displayName(of: $0) }
    }

    private var defaultsKey: String? {
        clientProxy.map { "psst.walkie.info.\($0.userID)" }
    }

    func start(clientProxy: ClientProxyProtocol) {
        guard self.clientProxy !== clientProxy else { return }
        stop()
        self.clientProxy = clientProxy
        if let defaultsKey, let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Info].self, from: data) {
            info = decoded
        }
        clientProxy.staticRoomSummaryProvider.roomListPublisher
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh(force: false) }
            .store(in: &cancellables)
        PsstPTTService.shared.$active
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.bind(active) }
            .store(in: &cancellables)
        rebuild()
        refresh(force: false)
    }

    func stop() {
        cancellables.removeAll()
        refreshTask?.cancel()
        monitors.values.forEach { $0.stop() }
        monitors = [:]
        info = [:]
        registeredUserIDs = [:]
        clientProxy = nil
    }

    private var activeCancellables = Set<AnyCancellable>()

    private func bind(_ active: PsstPTTWalkieTalkie?) {
        activeCancellables.removeAll()
        // A PTT room joined (or left) since: its monitor starts again.
        for (roomID, monitor) in monitors where monitor.isUnavailable {
            monitor.stop()
            monitors[roomID] = nil
        }
        if let active {
            active.$connectedUserIDs.map { _ in () }
                .merge(with: active.$floorStatus.map { _ in () }, active.$connection.map { _ in () })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.rebuild() }
                .store(in: &activeCancellables)
        }
        rebuild()
    }

    // MARK: Queries

    func parent(of roomID: String) -> PsstPTTParentState? {
        PsstPTTParentState(json: info[roomID]?.parentJSON)
    }

    func marker(of roomID: String) -> PsstWalkieMarker? {
        PsstWalkieMarker(json: info[roomID]?.markerJSON)
    }

    /// PSST (WALKIE-FIX 27.01.0): a room made as a walkie-talkie (its details never offer „Vysielačka“, which would only
    /// lead back to it).
    func isDedicatedWalkie(_ roomID: String) -> Bool {
        marker(of: roomID) != nil
    }

    func roomIDs(withMarker kind: PsstWalkieKind) -> [String] {
        info.compactMap { roomID, info in PsstWalkieMarker(json: info.markerJSON)?.kind == kind ? roomID : nil }
    }

    /// The listed (joined) walkie-talkies, for the room switcher.
    var listedRooms: [PsstWalkieRoomRef] {
        listModel.rows.filter { !$0.isInvite }.map { PsstWalkieRoomRef(id: $0.roomID, name: $0.name) }
    }

    /// Connected people of a room: its live call (when this device has joined the PTT room) and the people who have
    /// it joined on an iPhone (nil = unknown).
    func connectedUserIDs(of roomID: String) -> [String]? {
        PsstWalkieList.mergeConnected(live: monitors[roomID]?.participants, registered: registeredUserIDs[roomID])
    }

    /// PSST (R-2701-IOS2): the parent room of a PTT room, from the known parent states.
    func parentRoomID(ofPTTRoom pttRoomID: String) -> String? {
        var pairs: [String: String] = [:]
        for (roomID, entry) in info {
            if let activeRoomID = PsstPTTParentState(json: entry.parentJSON)?.activeRoomID {
                pairs[roomID] = activeRoomID
            }
        }
        return PsstWalkieList.parentRoomID(ofPTTRoom: pttRoomID, pairs: pairs)
    }

    // MARK: PSST (R-2701-IOS2): who has a walkie-talkie joined

    /// While the tab is visible (`.task` of the list): asks the server every 20 s who has the listed walkie-talkies
    /// joined on an iPhone.
    func pollRegisteredMembers() async {
        while !Task.isCancelled {
            await refreshRegisteredMembers()
            let pause: Duration = listModel.rows.isEmpty ? .seconds(2) : .seconds(20)
            try? await Task.sleep(for: pause)
        }
    }

    private nonisolated enum MembersFetch: Sendable {
        case connected([String])
        /// 403 / 404: not a member any more, or not a walkie-talkie room.
        case unavailable
        case failed
    }

    private func refreshRegisteredMembers() async {
        guard let clientProxy, let session = PsstPTTService.serverSession(userID: clientProxy.userID) else { return }
        var rooms: [(parentRoomID: String, pttRoomID: String)] = []
        for row in listModel.rows where !row.isInvite {
            if let pttRoomID = row.parent?.activeRoomID {
                rooms.append((parentRoomID: row.roomID, pttRoomID: pttRoomID))
            }
        }
        var updated: [String: [String]] = [:]
        for room in rooms {
            guard !Task.isCancelled else { return }
            guard let request = PsstPTTServerRequests.members(session, roomID: room.pttRoomID) else { continue }
            switch await Self.fetchMembers(request) {
            case .connected(let userIDs):
                updated[room.parentRoomID] = userIDs
            case .unavailable:
                break
            case .failed:
                // Offline: keep what is known.
                if let known = registeredUserIDs[room.parentRoomID] {
                    updated[room.parentRoomID] = known
                }
            }
        }
        guard self.clientProxy === clientProxy, updated != registeredUserIDs else { return }
        registeredUserIDs = updated
        rebuild()
    }

    private nonisolated static func fetchMembers(_ request: URLRequest) async -> MembersFetch {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                guard let userIDs = PsstPTTServerRequests.connectedUserIDs(ofMembersResponse: data) else { return .failed }
                return .connected(userIDs)
            case 403, 404:
                return .unavailable
            default:
                MXLog.info("PSST walkie: members answered HTTP \(status)")
                return .failed
            }
        } catch {
            MXLog.info("PSST walkie: members failed: \(error.localizedDescription)")
            return .failed
        }
    }

    // MARK: Updates

    /// Known right away after a local change (creation, enable), before the next refresh.
    func note(roomID: String, parent: PsstPTTParentState?, marker: PsstWalkieMarker? = nil) {
        var entry = info[roomID] ?? Info(parentJSON: nil, markerJSON: nil, checkedAt: .now)
        if let parent { entry.parentJSON = parent.json }
        if let marker { entry.markerJSON = marker.json }
        entry.checkedAt = .now
        info[roomID] = entry
        persist()
        rebuild()
    }

    /// Reads the state of the rooms not checked recently (`force`: every room checked more than a minute ago).
    func refresh(force: Bool) {
        guard refreshTask == nil, let clientProxy else { return }
        let summaries = clientProxy.staticRoomSummaryProvider.roomListPublisher.value
        refreshTask = Task { [weak self] in
            await self?.refresh(summaries, clientProxy: clientProxy, force: force)
            self?.refreshTask = nil
        }
    }

    private func refresh(_ summaries: [RoomSummary], clientProxy: ClientProxyProtocol, force: Bool) async {
        let userID = clientProxy.userID
        let maxAge = force ? 60 : Self.staleAfter
        var changed = false
        for summary in summaries where !summary.isSpace && !PsstPTTRoomRegistry.shared.isPTTRoom(summary.id) {
            guard !Task.isCancelled else { return }
            if let known = info[summary.id], Date.now.timeIntervalSince(known.checkedAt) < maxAge { continue }
            var entry = info[summary.id] ?? Info(parentJSON: nil, markerJSON: nil, checkedAt: .now)
            if summary.isJoined {
                guard let parent = await Self.fetch(userID: userID, roomID: summary.id, eventType: PsstPTTEventType.parent),
                      let marker = await Self.fetch(userID: userID, roomID: summary.id, eventType: PsstPTTEventType.walkie) else {
                    continue // offline: keep what is known, try again later
                }
                entry.parentJSON = parent.json
                entry.markerJSON = marker.json
            } else if summary.joinRequestType?.isInvite == true {
                // Invites: only what the server put into the stripped state (the marker needs room_prejoin_state).
                entry.markerJSON = await Self.localState(summary.room, eventType: PsstPTTEventType.walkie)
            } else {
                continue
            }
            entry.checkedAt = .now
            let isNewlyFound = info[summary.id]?.parentJSON != entry.parentJSON || info[summary.id]?.markerJSON != entry.markerJSON
            if info[summary.id] != entry { changed = true }
            info[summary.id] = entry
            if isNewlyFound { rebuild() } // the list fills while the first refresh runs
            // A PTT room of a parent turned off is left (A0.4).
            if let parent = PsstPTTParentState(json: entry.parentJSON), !parent.isEnabled {
                PsstPTTService.shared.leavePTTRoom(parentRoomID: summary.id)
            }
        }
        await leavePTTRoomsOfLeftParents(clientProxy: clientProxy)
        if changed { persist() }
        rebuild()
    }

    private enum Fetched {
        case content(String)
        case notSet

        var json: String? {
            if case .content(let json) = self { return json }
            return nil
        }
    }

    private static func fetch(userID: String, roomID: String, eventType: String) async -> Fetched? {
        switch await PsstStateFetcher.shared.fetch(userID: userID, roomID: roomID, eventType: eventType) {
        case .content(let json): .content(json)
        case .notSet: .notSet
        case .failed: nil
        }
    }

    private static func localState(_ room: Room, eventType: String) async -> String? {
        (try? await room.stateEvents(eventType: stateEventTypeFromString(s: eventType)))?.first?.contentJson
    }

    /// A0.4: the PTT room is left together with its parent.
    private func leavePTTRoomsOfLeftParents(clientProxy: ClientProxyProtocol) async {
        for (parentID, pttID) in PsstPTTRoomRegistry.shared.parentPairs() {
            switch await clientProxy.roomForIdentifier(parentID) {
            case .left, .banned:
                if case .joined = await clientProxy.roomForIdentifier(pttID) {
                    PsstPTTService.shared.leavePTTRoom(parentRoomID: parentID)
                }
            default:
                break
            }
        }
    }

    private func persist() {
        guard let defaultsKey, let data = try? JSONEncoder().encode(info) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    /// Builds the list rows and keeps a live monitor for every listed room whose PTT room this device has joined.
    func rebuild() {
        guard let clientProxy else { return }
        let active = PsstPTTService.shared.active
        var inputs: [PsstWalkieRoomInput] = []
        var listed = Set<String>()
        for summary in clientProxy.staticRoomSummaryProvider.roomListPublisher.value where !summary.isSpace {
            let isInvite = summary.joinRequestType?.isInvite == true
            guard summary.isJoined || isInvite else { continue }
            let parent = self.parent(of: summary.id)
            var input = PsstWalkieRoomInput(roomID: summary.id, name: summary.name, avatarURL: summary.avatarURL, isInvite: isInvite,
                                            isDirect: summary.isDirect, marker: marker(of: summary.id), parent: parent,
                                            lastActivity: summary.lastMessageDate,
                                            isPTTRoom: PsstPTTRoomRegistry.shared.isPTTRoom(summary.id))
            if let active, active.parentRoomID == summary.id, active.connection != .failed {
                input.isMeConnected = active.connection == .connected
                input.connectedUserIDs = active.connectedUserIDs
                if case .speaking(let userID) = active.floorStatus { input.speakerUserID = userID }
            } else if let monitor = monitors[summary.id] {
                input.connectedUserIDs = monitor.participants
                input.speakerUserID = monitor.speakerUserID
            }
            // PSST (R-2701-IOS2): plus the people who have the walkie-talkie joined on an iPhone.
            if !isInvite {
                input.connectedUserIDs = PsstWalkieList.mergeConnected(live: input.connectedUserIDs, registered: registeredUserIDs[summary.id])
            }
            if input.isListed {
                listed.insert(summary.id)
                if !isInvite, let pttRoomID = parent?.activeRoomID, monitors[summary.id] == nil {
                    let monitor = PsstWalkieMonitor(parentRoomID: summary.id, pttRoomID: pttRoomID, clientProxy: clientProxy) { [weak self] in
                        self?.rebuild()
                    }
                    monitors[summary.id] = monitor
                }
            }
            inputs.append(input)
        }
        for (roomID, monitor) in monitors where !listed.contains(roomID) || parent(of: roomID)?.activeRoomID != monitor.pttRoomID {
            monitor.stop()
            monitors[roomID] = nil
        }
        listModel.update(inputs)
    }
}

// MARK: - Live status of a PTT room

/// Who is connected (RTC memberships) and who speaks (floor events) in a PTT room this device has joined. Rooms whose
/// PTT room isn't joined show no live status (A0.4).
@MainActor
final class PsstWalkieMonitor {
    let pttRoomID: String
    private(set) var participants: [String]?
    private(set) var speakerUserID: String?
    /// The PTT room isn't joined on this device (no live status).
    private(set) var isUnavailable = false

    private let onChange: () -> Void
    private var floor: PsstPTTFloor
    private var cancellables = Set<AnyCancellable>()
    private var floorSubscription: TaskHandle?
    private var tickTask: Task<Void, Never>?
    private var isStopped = false

    init(parentRoomID: String, pttRoomID: String, clientProxy: ClientProxyProtocol, onChange: @escaping () -> Void) {
        self.pttRoomID = pttRoomID
        self.onChange = onChange
        floor = PsstPTTFloor(ownUserID: clientProxy.userID)
        Task { await start(clientProxy: clientProxy) }
    }

    func stop() {
        isStopped = true
        cancellables.removeAll()
        floorSubscription?.cancel()
        floorSubscription = nil
        tickTask?.cancel()
    }

    private func start(clientProxy: ClientProxyProtocol) async {
        guard !isStopped, case .joined(let room) = await clientProxy.roomForIdentifier(pttRoomID), !isStopped else {
            isUnavailable = true
            return
        }
        room.subscribeToRoomInfoUpdates()
        room.infoPublisher
            .map(\.activeRoomCallParticipants)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] participants in
                guard let self else { return }
                self.participants = participants
                _ = floor.updateParticipants(Set(participants), now: .now)
                update()
            }
            .store(in: &cancellables)
        floorSubscription = (room as? PsstRoomKeyedStateAccess)?
            .psstSubscribeToMessageLikeEvents(eventType: PsstPTTEventType.floor) { [weak self] _, senderID, timestamp, contentJSON in
                guard let event = PsstPTTFloorEvent(json: contentJSON) else { return }
                let input = PsstPTTFloorInput(senderID: senderID, timestamp: timestamp, event: event)
                Task { @MainActor in
                    guard let self, !self.isStopped else { return }
                    _ = self.floor.receive(input, now: .now)
                    self.update()
                }
            }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                _ = floor.tick(now: .now)
                update()
            }
        }
        // Names of the people in the PTT room for the subtitle.
        await room.updateMembers()
        for member in room.membersPublisher.value {
            if let name = member.displayName, !name.isEmpty {
                PsstPTTNameCache.shared.set(name, for: member.userID)
            }
        }
        onChange()
    }

    private func update() {
        let speaker: String? = if case .speaking(let userID) = floor.status { userID } else { nil }
        speakerUserID = speaker
        onChange()
    }
}

// MARK: - Router (the tab)

@MainActor
final class PsstWalkieRouter {
    static let shared = PsstWalkieRouter()

    private weak var stack: NavigationStackCoordinator?
    private var userSession: UserSessionProtocol?
    private var selectTab: (() -> Void)?
    private var openRoute: ((AppRoute) -> Void)?
    private weak var roomCoordinator: PsstWalkieRoomCoordinator?

    /// Called by UserSessionFlowCoordinator, which owns the tab.
    func register(stack: NavigationStackCoordinator, userSession: UserSessionProtocol,
                  selectTab: @escaping () -> Void, openRoute: @escaping (AppRoute) -> Void) {
        self.stack = stack
        self.userSession = userSession
        self.selectTab = selectTab
        self.openRoute = openRoute
        let list = PsstWalkieDirectory.shared.listModel
        list.onOpen = { [weak self] roomID in self?.openRoom(roomID) }
        list.onCreate = { [weak self] in self?.openCreate() }
        list.onAccept = { [weak self] roomID in Task { await self?.accept(roomID) } }
        list.onDecline = { [weak self] roomID in Task { await self?.decline(roomID) } }
        PsstWalkieDirectory.shared.start(clientProxy: userSession.clientProxy)
        stack.setRootCoordinator(PsstWalkieListCoordinator(mediaProvider: userSession.mediaProvider))
    }

    /// Shows the walkie room screen of `roomID` in the tab.
    func openRoom(_ roomID: String) {
        guard let stack, let userSession else { return }
        selectTab?()
        stack.setSheetCoordinator(nil)
        if let roomCoordinator, roomCoordinator.roomID == roomID, stack.stackCoordinators.last === roomCoordinator {
            return
        }
        let coordinator = PsstWalkieRoomCoordinator(roomID: roomID, userSession: userSession)
        roomCoordinator = coordinator
        stack.popToRoot(animated: false)
        stack.push(coordinator)
    }

    /// „Rozhovor“: the text chat of the same room.
    func openChat(_ roomID: String) {
        openRoute?(.room(roomID: roomID, via: []))
    }

    /// PSST (WALKIE-FIX 27.01.0): „Nastavenia vysielačky“ — the walkie-talkie's own settings in a sheet (before: the
    /// room details, which for a 1:1 walkie-talkie were the person's profile with a „Vysielačka“ item leading back).
    func openSettings(_ roomID: String) {
        guard let stack, let userSession else { return }
        let roomName = PsstWalkieDirectory.shared.listedRooms.first { $0.id == roomID }?.name ?? ""
        let coordinator = PsstWalkieSettingsCoordinator(roomID: roomID, roomName: roomName, userSession: userSession,
                                                        onDone: { [weak self] in self?.stack?.setSheetCoordinator(nil) },
                                                        onRoomDetails: { [weak self] in
                                                            self?.stack?.setSheetCoordinator(nil)
                                                            self?.openRoute?(.roomDetails(roomID: roomID))
                                                        })
        stack.setSheetCoordinator(coordinator)
    }

    func openCreate() {
        guard let stack, let userSession else { return }
        let coordinator = PsstWalkieCreateCoordinator(userSession: userSession) { [weak self] roomID in
            self?.stack?.setSheetCoordinator(nil)
            if let roomID { self?.openRoom(roomID) }
        }
        stack.setSheetCoordinator(coordinator)
    }

    /// A4: open the 1:1 walkie-talkie with `userID` (reused when it exists) or create it.
    @discardableResult
    func openDirect(userID: String) async -> Bool {
        guard let roomID = await create(.direct(userID: userID)) else { return false }
        openRoom(roomID)
        return true
    }

    /// Runs the two-step creation; the room ID on success.
    func create(_ request: PsstWalkieCreateRequest) async -> String? {
        guard let userSession, let pttBackend = PsstPTTService.shared.backend else { return nil }
        let backend = PsstWalkieSDKBackend(clientProxy: userSession.clientProxy)
        switch await PsstWalkieFlows.create(request, backend: backend, pttBackend: pttBackend) {
        case .success(let result):
            let marker: PsstWalkieMarker? = switch request {
            case .direct: PsstWalkieMarker(kind: .direct)
            case .group: PsstWalkieMarker(kind: .group)
            case .communityRoom: PsstWalkieMarker(kind: .community)
            case .existingRoom: nil
            }
            let parent = PsstPTTParentState(json: await pttBackend.readState(roomID: result.roomID, eventType: PsstPTTEventType.parent))
            PsstWalkieDirectory.shared.note(roomID: result.roomID, parent: parent, marker: marker)
            return result.roomID
        case .failure(let error):
            MXLog.error("PSST walkie: creation failed: \(error)")
            return nil
        }
    }

    private func accept(_ roomID: String) async {
        guard let clientProxy = userSession?.clientProxy else { return }
        if case .success = await clientProxy.joinRoom(roomID, via: [PsstPTTSpecs.serverName(of: roomID)].compactMap { $0 }) {
            PsstWalkieDirectory.shared.refresh(force: true)
            openRoom(roomID)
        }
    }

    private func decline(_ roomID: String) async {
        guard let clientProxy = userSession?.clientProxy,
              case .invited(let proxy) = await clientProxy.roomForIdentifier(roomID) else { return }
        _ = await proxy.rejectInvitation()
        PsstWalkieDirectory.shared.rebuild()
    }
}

final class PsstWalkieListCoordinator: CoordinatorProtocol {
    private let mediaProvider: MediaProviderProtocol

    init(mediaProvider: MediaProviderProtocol) {
        self.mediaProvider = mediaProvider
    }

    func toPresentable() -> AnyView {
        AnyView(PsstWalkieListScreen(model: PsstWalkieDirectory.shared.listModel, mediaProvider: mediaProvider))
    }
}

private struct PsstWalkieListScreen: View {
    @ObservedObject var model: PsstWalkieListModel
    let mediaProvider: MediaProviderProtocol

    var body: some View {
        PsstWalkieListView(model: model) { row in
            LoadableAvatarImage(url: row.avatarURL, name: row.name, contentID: row.roomID,
                                avatarSize: .room(on: .chats), mediaProvider: mediaProvider)
                .accessibilityHidden(true)
        }
        .onAppear { PsstWalkieDirectory.shared.refresh(force: true) }
        .refreshable { PsstWalkieDirectory.shared.refresh(force: true) }
        // PSST (R-2701-IOS2): who has each walkie-talkie joined, every 20 s while the list is visible.
        .task { await PsstWalkieDirectory.shared.pollRegisteredMembers() }
    }
}

// MARK: - „+ Nová vysielačka“

/// PSST (WALKIE-FIX 27.01.0): the sheet of „Nastavenia vysielačky“.
final class PsstWalkieSettingsCoordinator: CoordinatorProtocol {
    private let model: PsstWalkieSettingsModel
    private var cancellables = Set<AnyCancellable>()
    private var details: PsstPTTDetailsModel?

    @MainActor
    init(roomID: String, roomName: String, userSession: UserSessionProtocol,
         onDone: @escaping () -> Void, onRoomDetails: @escaping () -> Void) {
        model = PsstWalkieSettingsModel(roomName: roomName, isSystemChannelAvailable: PsstPTTSystemChannel.shared.isAvailable)
        model.onDone = onDone
        let clientProxy = userSession.clientProxy
        Task { [weak self] in
            guard case .joined(let roomProxy) = await clientProxy.roomForIdentifier(roomID) else { return }
            self?.roomLoaded(roomProxy, onRoomDetails: onRoomDetails)
        }
    }

    /// Admins of a group walkie-talkie: turning it off, and the group's other settings (a 1:1 walkie-talkie has none).
    @MainActor
    private func roomLoaded(_ roomProxy: JoinedRoomProxyProtocol, onRoomDetails: @escaping () -> Void) {
        let info = roomProxy.infoPublisher.value
        if model.roomName.isEmpty {
            model.roomName = info.displayName ?? ""
        }
        guard !info.isDirect else { return }
        if info.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstPTTEventType.parent)) ?? false {
            model.onRoomDetails = onRoomDetails
        }
        let details = PsstPTTDetailsModel(roomProxy: roomProxy)
        self.details = details
        let model = model
        details.$settings.sink { model.admin = $0 }.store(in: &cancellables)
    }

    func toPresentable() -> AnyView {
        AnyView(NavigationStack { PsstWalkieSettingsView(model: model) })
    }
}

final class PsstWalkieCreateCoordinator: CoordinatorProtocol {
    private let model = PsstWalkieCreateModel()

    @MainActor
    init(userSession: UserSessionProtocol, onFinish: @escaping (String?) -> Void) {
        let clientProxy = userSession.clientProxy
        model.onCancel = { onFinish(nil) }
        model.create = { request in
            guard let roomID = await PsstWalkieRouter.shared.create(request) else { return false }
            onFinish(roomID)
            return true
        }
        model.search = { term in
            guard case .success(let results) = await clientProxy.searchUsers(searchTerm: term, limit: 10) else { return [] }
            return results.results
                .filter { $0.id != clientProxy.userID }
                .map { PsstWalkieContact(id: $0.id, name: PsstNicknameStore.shared.displayName(for: $0.id, original: $0.displayName) ?? $0.id) }
        }
        model.loadCommunityRooms = { spaceID in await Self.communityRooms(spaceID: spaceID, clientProxy: clientProxy) }
        model.contacts = Self.contacts(clientProxy: clientProxy)
        let model = model
        Task { model.communities = await Self.adminCommunities(clientProxy: clientProxy) }
    }

    func toPresentable() -> AnyView {
        AnyView(PsstWalkieCreateView(model: model))
    }

    /// The people of my DMs, most recent first.
    @MainActor
    private static func contacts(clientProxy: ClientProxyProtocol) -> [PsstWalkieContact] {
        var seen = Set<String>()
        return clientProxy.staticRoomSummaryProvider.roomListPublisher.value
            .filter { $0.isDirect && $0.isJoined && !PsstPTTRoomRegistry.shared.isPTTRoom($0.id) }
            .sorted { ($0.lastMessageDate ?? .distantPast) > ($1.lastMessageDate ?? .distantPast) }
            .compactMap { summary -> PsstWalkieContact? in
                guard let hero = summary.heroes.first(where: { $0.id != clientProxy.userID }), seen.insert(hero.id).inserted else {
                    return nil
                }
                let name = PsstNicknameStore.shared.displayName(for: hero.id, original: hero.displayName) ?? hero.id
                return PsstWalkieContact(id: hero.id, name: name)
            }
    }

    /// Communities where I may add rooms (PL ≥ 50 for m.space.child).
    @MainActor
    private static func adminCommunities(clientProxy: ClientProxyProtocol) async -> [PsstWalkieRoomRef] {
        var communities: [PsstWalkieRoomRef] = []
        for space in clientProxy.spaceService.topLevelSpacesPublisher.value where space.state == .joined {
            guard case .joined(let proxy) = await clientProxy.roomForIdentifier(space.id),
                  proxy.infoPublisher.value.powerLevels?.canOwnUser(sendStateEvent: .spaceChild) ?? false else {
                continue
            }
            communities.append(PsstWalkieRoomRef(id: space.id, name: space.name))
        }
        return communities
    }

    /// Joined groups / channels of the community where I am PL ≥ 50 and the walkie-talkie is not on yet.
    @MainActor
    private static func communityRooms(spaceID: String, clientProxy: ClientProxyProtocol) async -> [PsstWalkieRoomRef] {
        let descendants = clientProxy.spaceService.spaceFilterPublisher.value.first { $0.room.id == spaceID }?.descendants ?? []
        var rooms: [PsstWalkieRoomRef] = []
        for roomID in descendants.sorted() where !PsstPTTRoomRegistry.shared.isPTTRoom(roomID)
            && PsstWalkieDirectory.shared.parent(of: roomID)?.activeRoomID == nil {
            guard case .joined(let proxy) = await clientProxy.roomForIdentifier(roomID) else { continue }
            let info = proxy.infoPublisher.value
            guard !info.isSpace, !info.isDirect,
                  info.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstPTTEventType.parent)) ?? false,
                  // A channel's discussion room isn't offered: the walkie-talkie goes on the channel itself.
                  PsstRoomsRegistry.shared.kind(of: roomID) != .discussion else {
                continue
            }
            rooms.append(PsstWalkieRoomRef(id: roomID, name: info.displayName ?? roomID))
        }
        return rooms.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Walkie room screen

final class PsstWalkieRoomCoordinator: CoordinatorProtocol {
    let roomID: String
    private let controller: PsstWalkieRoomController

    @MainActor
    init(roomID: String, userSession: UserSessionProtocol) {
        self.roomID = roomID
        controller = PsstWalkieRoomController(roomID: roomID, userSession: userSession)
    }

    func stop() {
        controller.stop()
    }

    func toPresentable() -> AnyView {
        AnyView(PsstWalkieRoomView(model: controller.model)
            .navigationBarTitleDisplayMode(.inline))
    }
}

@MainActor
final class PsstWalkieRoomController {
    let model: PsstWalkieRoomModel

    private let roomID: String
    private let userSession: UserSessionProtocol
    private var pttRoomID: String?
    private var cancellables = Set<AnyCancellable>()
    private var activeCancellables = Set<AnyCancellable>()
    private var refreshTask: Task<Void, Never>?

    init(roomID: String, userSession: UserSessionProtocol) {
        self.roomID = roomID
        self.userSession = userSession
        let summary = userSession.clientProxy.roomSummaryForIdentifier(roomID)
        model = PsstWalkieRoomModel(roomID: roomID, roomName: summary?.name ?? pttTr("ptt_title"))
        model.rooms = PsstWalkieDirectory.shared.listedRooms
        model.onSwitch = { PsstWalkieRouter.shared.openRoom($0) }
        model.onChat = { PsstWalkieRouter.shared.openChat(roomID) }
        model.onSettings = { PsstWalkieRouter.shared.openSettings(roomID) }
        model.onDisconnect = { PsstPTTService.shared.disconnect() }
        model.onPressBegan = { PsstPTTService.shared.active?.pressBegan() }
        model.onPressEnded = { PsstPTTService.shared.active?.pressEnded() }
        model.onDismissSendFailure = { PsstPTTService.shared.active?.dismissSendFailure() }
        model.onShowUnsignedDevices = { PsstPTTSheets.showUnsignedDevices() }
        model.onShowDiagnostics = { PsstPTTSheets.showDiagnostics() }
        model.onConnect = { [weak self] in
            guard let self, let pttRoomID else { return }
            let name = model.roomName
            Task { await PsstPTTService.shared.connect(pttRoomID: pttRoomID, parentRoomID: roomID, parentName: name) }
        }
        PsstWalkieDirectory.shared.listModel.$rows
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.directoryChanged() }
            .store(in: &cancellables)
        PsstPTTService.shared.$active
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.bind(active) }
            .store(in: &cancellables)
        refreshTask = Task { [weak self] in await self?.load() }
    }

    func stop() {
        cancellables.removeAll()
        activeCancellables.removeAll()
        refreshTask?.cancel()
    }

    private func load() async {
        guard case .joined(let proxy) = await userSession.clientProxy.roomForIdentifier(roomID),
              let room = proxy as? PsstRoomStateAccess,
              let backend = PsstPTTService.shared.backend else {
            model.setup = .unfinished
            return
        }
        model.roomName = proxy.infoPublisher.value.displayName ?? model.roomName
        let canChange = proxy.infoPublisher.value.powerLevels?.canOwnUser(sendStateEvent: stateEventTypeFromString(s: PsstPTTEventType.parent)) ?? false
        model.isAdmin = canChange
        var parent = PsstPTTParentState(json: await PsstRoomsState.read(PsstPTTEventType.parent, room: room))
        let marker = PsstWalkieMarker(json: await PsstRoomsState.read(PsstPTTEventType.walkie, room: room))
        if PsstWalkieList.needsSetupCompletion(marker: marker, parent: parent, canChangeState: canChange) {
            // A0.3: step 2 of the creation failed before; finish it now.
            model.setup = .finishing
            if await PsstWalkieFlows.finishSetupIfNeeded(roomID: roomID, backend: backend) {
                parent = PsstPTTParentState(json: await backend.readState(roomID: roomID, eventType: PsstPTTEventType.parent))
            }
        }
        PsstWalkieDirectory.shared.note(roomID: roomID, parent: parent, marker: marker)
        if let pttRoomID = parent?.activeRoomID {
            self.pttRoomID = pttRoomID
            PsstPTTRoomRegistry.shared.markPTTRoom(pttRoomID, parentRoomID: roomID)
            model.setup = .ready
        } else {
            model.setup = .unfinished
        }
        bind(PsstPTTService.shared.active)
    }

    private func directoryChanged() {
        model.rooms = PsstWalkieDirectory.shared.listedRooms
        if PsstPTTService.shared.active?.parentRoomID != roomID {
            model.people = PsstWalkieDirectory.shared.connectedUserIDs(of: roomID).map(people)
        }
    }

    private func bind(_ active: PsstPTTWalkieTalkie?) {
        activeCancellables.removeAll()
        guard let active, active.parentRoomID == roomID else {
            model.connection = .disconnected
            model.floor = .idle
            model.speakerName = nil
            model.sendFailure = nil
            model.connectFailure = nil
            model.hasUnsignedDevices = false
            model.people = PsstWalkieDirectory.shared.connectedUserIDs(of: roomID).map(people)
            return
        }
        active.$connectFailure.sink { [weak self] in self?.model.connectFailure = $0 }.store(in: &activeCancellables)
        active.$hasUnsignedDevices.sink { [weak self] in self?.model.hasUnsignedDevices = $0 }.store(in: &activeCancellables)
        active.$connection.sink { [weak self] in self?.model.connection = $0 }.store(in: &activeCancellables)
        active.$floorStatus.sink { [weak self] in self?.model.floor = $0 }.store(in: &activeCancellables)
        active.$speakerName.sink { [weak self] in self?.model.speakerName = $0 }.store(in: &activeCancellables)
        active.$sendFailure.sink { [weak self] in self?.model.sendFailure = $0 }.store(in: &activeCancellables)
        active.$connectedUserIDs.sink { [weak self] ids in
            guard let self else { return }
            model.people = people(ids)
        }
        .store(in: &activeCancellables)
    }

    private func people(_ userIDs: [String]) -> [PsstWalkiePerson] {
        let ownUserID = userSession.clientProxy.userID
        var seen = Set<String>()
        return userIDs.filter { seen.insert($0).inserted }.map { userID in
            PsstWalkiePerson(id: userID, name: userID == ownUserID ? pttTr("walkie_me") : PsstPTTWalkieTalkie.displayName(of: userID))
        }
    }
}

// MARK: - Room header (A5)

/// The walkie-talkie icon in the room header: enabled → the walkie room screen; off and I am PL ≥ 50 → the enable
/// sheet; otherwise (and in DMs while off) nothing.
struct PsstWalkieHeaderHost: View {
    @ObservedObject var session: PsstRoomsScreenSession

    var body: some View {
        if let bar = session.ptt {
            PsstWalkieHeaderButtonHost(bar: bar)
        }
    }
}

private struct PsstWalkieHeaderButtonHost: View {
    @ObservedObject var bar: PsstPTTRoomBar
    @State private var enableSheet: EnableSheet?

    private struct EnableSheet: Identifiable {
        let id = UUID()
        let model: PsstWalkieEnableModel
    }

    var body: some View {
        if bar.model != nil {
            PsstWalkieHeaderButton { PsstWalkieRouter.shared.openRoom(bar.roomID) }
        } else if bar.canEnable {
            PsstWalkieHeaderButton { presentEnable() }
                .sheet(item: $enableSheet) { sheet in
                    PsstWalkieEnableSheet(model: sheet.model)
                }
        }
    }

    private func presentEnable() {
        let model = PsstWalkieEnableModel()
        let roomID = bar.roomID
        model.onCancel = { enableSheet = nil }
        model.enable = {
            guard let backend = PsstPTTService.shared.backend,
                  case .success(let pttRoomID) = await PsstPTTFlows.enable(parentRoomID: roomID, backend: backend) else {
                return false
            }
            PsstWalkieDirectory.shared.note(roomID: roomID, parent: .on(roomID: pttRoomID))
            enableSheet = nil
            PsstWalkieRouter.shared.openRoom(roomID)
            return true
        }
        enableSheet = EnableSheet(model: model)
    }
}

// MARK: - Contact profile (A4)

struct PsstWalkieProfileSection: View {
    let userID: String
    @State private var isWorking = false

    var body: some View {
        Section {
            PsstWalkieProfileButton(isWorking: isWorking) {
                isWorking = true
                Task {
                    await PsstWalkieRouter.shared.openDirect(userID: userID)
                    isWorking = false
                }
            }
        }
    }
}

// MARK: - PSST (R-2701-IOS2): „X ťa volá na vysielačku“

/// „Pripojiť“ (or a tap) on a walkie-talkie invite notification: connects the walkie-talkie of the invite's PTT room
/// and shows its screen. The action is a foreground one, so the push-to-talk channel is joined in response to the
/// user's action (Apple requires that for requestJoinChannel).
@MainActor
enum PsstWalkieInviteHandler {
    private static var task: Task<Void, Never>?

    static func accept(pttRoomID: String, receiverID: String?) {
        MXLog.info("PSST walkie: invite accepted for \(pttRoomID)")
        task?.cancel()
        task = Task {
            await connect(pttRoomID: pttRoomID, receiverID: receiverID)
        }
    }

    private static func connect(pttRoomID: String, receiverID: String?) async {
        // At a cold launch the session registers a moment after the app opens.
        var attempts = 0
        while PsstPTTService.shared.userSession == nil, attempts < 60 {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            attempts += 1
        }
        guard let userSession = PsstPTTService.shared.userSession else {
            MXLog.error("PSST walkie: no session for the invite")
            return
        }
        if let receiverID, receiverID != userSession.clientProxy.userID {
            MXLog.warning("PSST walkie: the invite is for another account")
            return
        }
        guard let parentRoomID = await parentRoomID(ofPTTRoom: pttRoomID, userSession: userSession) else {
            MXLog.error("PSST walkie: the parent room of \(pttRoomID) is unknown")
            return
        }
        guard !Task.isCancelled else { return }
        let parentName = userSession.clientProxy.roomSummaryForIdentifier(parentRoomID)?.name ?? pttTr("ptt_title")
        PsstPTTRoomRegistry.shared.markPTTRoom(pttRoomID, parentRoomID: parentRoomID)
        PsstWalkieRouter.shared.openRoom(parentRoomID)
        await PsstPTTService.shared.connect(pttRoomID: pttRoomID, parentRoomID: parentRoomID, parentName: parentName)
    }

    /// Known pairs first (this device's registry, the tab's directory), then the PTT room's own state (local when the
    /// room is joined, else from the server).
    private static func parentRoomID(ofPTTRoom pttRoomID: String, userSession: UserSessionProtocol) async -> String? {
        if let known = PsstWalkieList.parentRoomID(ofPTTRoom: pttRoomID, pairs: PsstPTTRoomRegistry.shared.parentPairs()) {
            return known
        }
        if let known = PsstWalkieDirectory.shared.parentRoomID(ofPTTRoom: pttRoomID) {
            return known
        }
        if let backend = PsstPTTService.shared.backend,
           let state = PsstPTTRoomState(json: await backend.readState(roomID: pttRoomID, eventType: PsstPTTEventType.room)) {
            return state.parentRoomID
        }
        if case .content(let json) = await PsstStateFetcher.shared.fetch(userID: userSession.clientProxy.userID,
                                                                         roomID: pttRoomID,
                                                                         eventType: PsstPTTEventType.room),
           let state = PsstPTTRoomState(json: json) {
            return state.parentRoomID
        }
        return nil
    }
}
