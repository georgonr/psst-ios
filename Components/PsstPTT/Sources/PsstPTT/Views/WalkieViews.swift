// PSST (R-2701-UX A2–A5): the „Vysielačka“ tab — the list of my walkie-talkies, „+ Nová vysielačka“ (three kinds), the
// walkie room screen (room switcher, „Rozhovor“, the big „Drž a hovor“ button, state line, connected people,
// „Odpojiť“) and the admin enable sheet. The app fills the models and implements the callbacks.
import PsstRooms
import SwiftUI

// MARK: - List

@MainActor
public final class PsstWalkieListModel: ObservableObject {
    /// The listed rooms, already filtered and sorted (``PsstWalkieList/rows(_:)``).
    @Published public private(set) var rows: [PsstWalkieRoomInput] = []
    @Published public var isLoading = true

    /// Display name of a user (custom contact name first).
    public var displayName: (String) -> String = { $0 }
    public var onOpen: ((String) -> Void)?
    public var onAccept: ((String) -> Void)?
    public var onDecline: ((String) -> Void)?
    public var onCreate: (() -> Void)?

    public init() { }

    public func update(_ rooms: [PsstWalkieRoomInput]) {
        let rows = PsstWalkieList.rows(rooms)
        if rows != self.rows { self.rows = rows }
        isLoading = false
    }
}

public struct PsstWalkieListView<Avatar: View>: View {
    @ObservedObject var model: PsstWalkieListModel
    let avatar: (PsstWalkieRoomInput) -> Avatar

    public init(model: PsstWalkieListModel, @ViewBuilder avatar: @escaping (PsstWalkieRoomInput) -> Avatar) {
        self.model = model
        self.avatar = avatar
    }

    public var body: some View {
        Group {
            if model.rows.isEmpty, !model.isLoading {
                emptyState
            } else {
                List {
                    // PSST (R-2701-IOS C): the create action first, never only the toolbar „+“.
                    Section {
                        createRow
                    }
                    Section {
                        ForEach(model.rows, id: \.roomID) { row in
                            rowView(row)
                        }
                    }
                }
            }
        }
        .navigationTitle(pttTr("ptt_title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.onCreate?()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(pttTr("walkie_new"))
            }
        }
    }

    /// PSST (R-2701-IOS C): „+ Nová vysielačka“ at the top of the list, with the three kinds it offers.
    private var createRow: some View {
        Button {
            model.onCreate?()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.accentColor))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttTr("walkie_new"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(PsstWalkieList.createKinds)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pttTr("walkie_new"))
        .accessibilityHint(PsstWalkieList.createKinds)
        .accessibilityAddTraits(.isButton)
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 48))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(pttTr("walkie_empty"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(pttTr("walkie_new")) {
                    model.onCreate?()
                }
                .buttonStyle(.borderedProminent)
                PsstHelpLink(topic: "walkie-talkie", title: pttTr("walkie_more_help"))
            }
            .padding(32)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func rowView(_ row: PsstWalkieRoomInput) -> some View {
        let content = HStack(spacing: 12) {
            avatar(row)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                if row.isInvite {
                    Text(pttTr("walkie_invite"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if let subtitle = PsstWalkieList.subtitle(row, name: model.displayName) {
                    HStack(spacing: 6) {
                        // PSST (R-2701-IOS2): somebody has this walkie-talkie joined (live call or on an iPhone).
                        if row.isAnyoneConnected {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                        }
                        Text(subtitle.text)
                            .font(.subheadline.weight(subtitle.isHighlighted ? .semibold : .regular))
                            .foregroundStyle(subtitle.isHighlighted ? Color.accentColor : .secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            if row.isMeConnected {
                Circle()
                    .fill(Color.green)
                    .frame(width: 10, height: 10)
                    .accessibilityLabel(pttTr("ptt_connected"))
            }
        }
        if row.isInvite {
            VStack(alignment: .leading, spacing: 8) {
                content
                HStack {
                    Button(pttTr("walkie_decline"), role: .destructive) { model.onDecline?(row.roomID) }
                        .buttonStyle(.bordered)
                    Button(pttTr("walkie_accept")) { model.onAccept?(row.roomID) }
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            Button {
                model.onOpen?(row.roomID)
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Create

public extension PsstWalkieList {
    /// PSST (R-2701-IOS C): the subtitle of „+ Nová vysielačka“ —
    /// "S jedným kontaktom · Izba s viacerými ľuďmi · Pre komunitu" (the three kinds of the choice sheet).
    static var createKinds: String {
        [pttTr("walkie_kind_direct"), pttTr("walkie_kind_group"), pttTr("walkie_kind_community")].joined(separator: " · ")
    }
}

public struct PsstWalkieContact: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct PsstWalkieRoomRef: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

@MainActor
public final class PsstWalkieCreateModel: ObservableObject {
    public enum Step: Hashable {
        case direct
        case group
        case community
        case communityRoom(PsstWalkieRoomRef)
    }

    /// Known people (DM partners); search results are added by ``search``.
    @Published public var contacts: [PsstWalkieContact] = []
    /// Communities where I am PL ≥ 50.
    @Published public var communities: [PsstWalkieRoomRef] = []
    @Published public private(set) var isWorking = false
    @Published public var errorText: String?

    public var search: ((String) async -> [PsstWalkieContact])?
    /// Groups / channels of a community where I am PL ≥ 50 and the walkie-talkie is off.
    public var loadCommunityRooms: ((String) async -> [PsstWalkieRoomRef])?
    /// Creates the walkie-talkie and opens it; `false` on failure.
    public var create: ((PsstWalkieCreateRequest) async -> Bool)?
    public var onCancel: (() -> Void)?

    public init() { }

    public func run(_ request: PsstWalkieCreateRequest) async {
        guard !isWorking, let create else { return }
        isWorking = true
        errorText = nil
        if !(await create(request)) {
            errorText = pttTr("walkie_create_failed")
        }
        isWorking = false
    }
}

public struct PsstWalkieCreateView: View {
    @ObservedObject var model: PsstWalkieCreateModel

    public init(model: PsstWalkieCreateModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            List {
                kindRow(.direct, title: "walkie_kind_direct", hint: "walkie_kind_direct_hint", icon: "person")
                kindRow(.group, title: "walkie_kind_group", hint: "walkie_kind_group_hint", icon: "person.3")
                kindRow(.community, title: "walkie_kind_community", hint: "walkie_kind_community_hint", icon: "building.2")
            }
            .navigationTitle(pttTr("walkie_new"))
            .navigationDestination(for: PsstWalkieCreateModel.Step.self) { step in
                switch step {
                case .direct:
                    PsstWalkiePeoplePicker(model: model, isMultiple: false)
                case .group:
                    PsstWalkiePeoplePicker(model: model, isMultiple: true)
                case .community:
                    PsstWalkieCommunityPicker(model: model)
                case .communityRoom(let community):
                    PsstWalkieCommunityRoomForm(model: model, community: community)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pttTr("walkie_cancel")) { model.onCancel?() }
                }
            }
        }
    }

    private func kindRow(_ step: PsstWalkieCreateModel.Step, title: String, hint: String, icon: String) -> some View {
        NavigationLink(value: step) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttTr(title))
                    Text(pttTr(hint))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: icon)
            }
        }
    }
}

struct PsstWalkiePeoplePicker: View {
    @ObservedObject var model: PsstWalkieCreateModel
    let isMultiple: Bool
    @State private var query = ""
    @State private var results: [PsstWalkieContact] = []
    @State private var selected: [PsstWalkieContact] = []
    @State private var name = pttTr("walkie_default_name")

    var body: some View {
        List {
            if isMultiple {
                Section(pttTr("walkie_name")) {
                    TextField(pttTr("walkie_name"), text: $name)
                }
            }
            Section {
                TextField(pttTr("walkie_search_people"), text: $query)
                    .autocorrectionDisabled()
                ForEach(shown) { contact in
                    Button {
                        tap(contact)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(contact.name).foregroundStyle(.primary)
                                Text(contact.id).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isMultiple, selected.contains(contact) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isWorking)
                }
            } header: {
                Text(pttTr(isMultiple ? "walkie_pick_people" : "walkie_pick_contact"))
            } footer: {
                if let errorText = model.errorText {
                    Text(errorText).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(pttTr(isMultiple ? "walkie_kind_group" : "walkie_kind_direct"))
        .toolbar {
            if isMultiple {
                ToolbarItem(placement: .confirmationAction) {
                    if model.isWorking {
                        ProgressView()
                    } else {
                        Button(pttTr("walkie_create")) {
                            Task { await model.run(.group(name: name, invite: selected.map(\.id))) }
                        }
                        .disabled(selected.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } else if model.isWorking {
                ToolbarItem(placement: .confirmationAction) { ProgressView() }
            }
        }
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 2, let search = model.search else {
                results = []
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            results = await search(term)
        }
    }

    /// Selected first (multi), then the known contacts matching the query, then the search results.
    private var shown: [PsstWalkieContact] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = model.contacts.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term) }
        var seen = Set<String>()
        return (selected + known + results).filter { seen.insert($0.id).inserted }
    }

    private func tap(_ contact: PsstWalkieContact) {
        if isMultiple {
            if let index = selected.firstIndex(of: contact) {
                selected.remove(at: index)
            } else {
                selected.append(contact)
            }
        } else {
            Task { await model.run(.direct(userID: contact.id)) }
        }
    }
}

struct PsstWalkieCommunityPicker: View {
    @ObservedObject var model: PsstWalkieCreateModel

    var body: some View {
        List {
            if model.communities.isEmpty {
                Text(pttTr("walkie_community_none")).foregroundStyle(.secondary)
            }
            ForEach(model.communities) { community in
                NavigationLink(value: PsstWalkieCreateModel.Step.communityRoom(community)) {
                    Text(community.name)
                }
            }
        }
        .navigationTitle(pttTr("walkie_pick_community"))
    }
}

struct PsstWalkieCommunityRoomForm: View {
    @ObservedObject var model: PsstWalkieCreateModel
    let community: PsstWalkieRoomRef
    @State private var name = pttTr("walkie_default_name")
    @State private var rooms: [PsstWalkieRoomRef]?

    var body: some View {
        List {
            Section {
                TextField(pttTr("walkie_name"), text: $name)
                Button {
                    Task { await model.run(.communityRoom(name: name, spaceID: community.id)) }
                } label: {
                    Text(pttTr("walkie_create"))
                }
                .disabled(model.isWorking || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text(pttTr("walkie_community_new_room"))
            } footer: {
                if let errorText = model.errorText {
                    Text(errorText).foregroundStyle(.red)
                }
            }
            Section(pttTr("walkie_community_existing")) {
                if let rooms {
                    if rooms.isEmpty {
                        Text(pttTr("walkie_community_no_rooms")).foregroundStyle(.secondary)
                    }
                    ForEach(rooms) { room in
                        Button(room.name) {
                            Task { await model.run(.existingRoom(roomID: room.id)) }
                        }
                        .disabled(model.isWorking)
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(community.name)
        .toolbar {
            if model.isWorking {
                ToolbarItem(placement: .confirmationAction) { ProgressView() }
            }
        }
        .task {
            rooms = await model.loadCommunityRooms?(community.id) ?? []
        }
    }
}

// MARK: - Walkie room screen

public struct PsstWalkiePerson: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

@MainActor
public final class PsstWalkieRoomModel: ObservableObject {
    public enum Setup: Equatable, Sendable {
        case ready
        /// Step 2 of the creation runs again (marker without eu.macet.psst.ptt).
        case finishing
        /// The walkie-talkie isn't on and I can't finish it.
        case unfinished
    }

    @Published public var roomID: String
    @Published public var roomName: String
    /// My walkie-talkies, for the switcher.
    @Published public var rooms: [PsstWalkieRoomRef] = []
    @Published public var setup: Setup = .ready
    @Published public var connection: PsstPTTConnection = .disconnected
    @Published public var floor: PsstPTTFloorStatus = .idle
    @Published public var speakerName: String?
    /// Connected people (nil = unknown: the PTT room hasn't been joined on this device).
    @Published public var people: [PsstWalkiePerson]?
    @Published public var isAdmin = false
    /// PSST (R-2701-UX QA, Q4): a take that could not be sent (an alert until dismissed).
    @Published public var sendFailure: PsstPTTSendFailure?
    /// PSST (WALKIE-FIX 27.01.0): why the last connect failed (shown under the state line with „Skúsiť znova“).
    @Published public var connectFailure: PsstPTTConnectFailure?
    /// PSST (R-2701-IOS B): the own account has unverified devices — the walkie-talkie works, a small notice says so.
    @Published public var hasUnsignedDevices = false

    public var onSwitch: ((String) -> Void)?
    public var onShowUnsignedDevices: (() -> Void)?
    /// PSST (R-2701-IOS A): the hidden „Diagnostika“ (long press on the state line, or the small ⓘ).
    public var onShowDiagnostics: (() -> Void)?
    public var onChat: (() -> Void)?
    public var onConnect: (() -> Void)?
    public var onDisconnect: (() -> Void)?
    public var onPressBegan: (() -> Void)?
    public var onPressEnded: (() -> Void)?
    public var onSettings: (() -> Void)?
    public var onDismissSendFailure: (() -> Void)?

    public init(roomID: String, roomName: String) {
        self.roomID = roomID
        self.roomName = roomName
    }

    public enum StateStyle: Equatable, Sendable {
        case neutral
        case accent
        case strong
    }

    /// „Voľné“, „Hovorí X“, „Vysielaš“, „Nepripojené“ (plus connecting / failed).
    public var stateLine: (text: String, style: StateStyle) {
        switch connection {
        case .disconnected:
            return (pttTr("walkie_not_connected"), .neutral)
        case .connecting:
            return (pttTr("ptt_connecting"), .neutral)
        case .failed:
            return (pttTr("ptt_failed"), .strong)
        case .connected:
            switch floor {
            case .idle:
                return (pttTr("walkie_free"), .neutral)
            case .speaking:
                return (pttTr("walkie_speaking", speakerName ?? pttTr("ptt_unknown_speaker")), .accent)
            case .transmitting:
                return (pttTr("ptt_transmitting"), .strong)
            }
        }
    }
}

public struct PsstWalkieRoomView: View {
    @ObservedObject var model: PsstWalkieRoomModel
    @State private var isPressing = false

    public init(model: PsstWalkieRoomModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                stateLine
                if model.connection == .failed, let failure = model.connectFailure {
                    Text(failure.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }
                if model.hasUnsignedDevices {
                    PsstPTTUnsignedNotice { model.onShowUnsignedDevices?() }
                        .frame(maxWidth: 480)
                }
                switch model.setup {
                case .finishing:
                    ProgressView(pttTr("walkie_finishing_setup"))
                case .unfinished:
                    Text(pttTr("walkie_setup_unfinished"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                case .ready:
                    if model.connection == .connected {
                        talkButton
                    } else {
                        connectButton
                    }
                }
                peopleList
                if model.connection == .connected || model.connection == .connecting {
                    Button(pttTr("ptt_disconnect"), role: .destructive) { model.onDisconnect?() }
                        .buttonStyle(.bordered)
                    Button {
                        model.onShowDiagnostics?()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(pttTr("ptt_diagnostics"))
                }
                // PSST (WALKIE-FIX 27.01.0): the walkie-talkie's own settings, for everybody (the admin part inside).
                Button(pttTr("walkie_settings_link")) { model.onSettings?() }
                    .font(.footnote)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .psstPTTSendFailureAlert(model.sendFailure) { model.onDismissSendFailure?() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                switcher
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.onChat?()
                } label: {
                    Label(pttTr("walkie_chat"), systemImage: "bubble.left.and.bubble.right")
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    private var switcher: some View {
        Menu {
            ForEach(model.rooms) { room in
                Button {
                    model.onSwitch?(room.id)
                } label: {
                    if room.id == model.roomID {
                        Label(room.name, systemImage: "checkmark")
                    } else {
                        Text(room.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.roomName)
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.primary)
        }
        .accessibilityLabel(model.roomName)
    }

    private var stateLine: some View {
        let line = model.stateLine
        return Text(line.text)
            .font(line.style == .neutral ? .title3 : .title3.weight(.bold))
            .foregroundStyle(line.style == .strong ? Color.red : line.style == .accent ? Color.accentColor : Color.secondary)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.updatesFrequently)
            .onLongPressGesture { model.onShowDiagnostics?() }
    }

    private var connectButton: some View {
        Button {
            model.onConnect?()
        } label: {
            if model.connection == .connecting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(pttTr("ptt_connecting"))
                }
                .font(.title3.weight(.semibold))
                .frame(minWidth: 160, minHeight: 44)
            } else {
                // PSST (WALKIE-FIX 27.01.0): after a failure the same button tries again.
                Text(pttTr(model.connection == .failed ? "ptt_retry" : "ptt_connect"))
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 160, minHeight: 44)
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.connection == .connecting)
    }

    private var talkButton: some View {
        let color: Color = switch model.floor {
        case .transmitting: .red
        case .speaking: .gray
        case .idle: .accentColor
        }
        return VStack(spacing: 8) {
            Image(systemName: "mic.fill")
                .font(.system(size: 44))
            Text(pttTr("walkie_hold_to_talk"))
                .font(.headline)
        }
        .foregroundStyle(.white)
        .frame(width: 200, height: 200)
        .background(Circle().fill(color))
        .scaleEffect(isPressing ? 1.05 : 1)
        .animation(.easeOut(duration: 0.12), value: isPressing)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isPressing else { return }
                isPressing = true
                model.onPressBegan?()
            }
            .onEnded { _ in
                guard isPressing else { return }
                isPressing = false
                model.onPressEnded?()
            })
        .accessibilityLabel(pttTr("walkie_hold_to_talk"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if isPressing {
                isPressing = false
                model.onPressEnded?()
            } else {
                isPressing = true
                model.onPressBegan?()
            }
        }
    }

    @ViewBuilder
    private var peopleList: some View {
        if let people = model.people {
            VStack(alignment: .leading, spacing: 8) {
                Text(pttTr("walkie_connected_people"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                if people.isEmpty {
                    Text(pttTr("walkie_nobody_connected"))
                        .foregroundStyle(.secondary)
                }
                ForEach(people) { person in
                    let isSpeaker = person.name == model.speakerName && model.floor != .idle
                    HStack(spacing: 10) {
                        Text(String(person.name.prefix(1)).uppercased())
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(isSpeaker ? Color.accentColor : Color.gray))
                            .accessibilityHidden(true)
                        Text(person.name)
                            .font(isSpeaker ? .body.weight(.bold) : .body)
                        if isSpeaker {
                            Image(systemName: "waveform")
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .frame(maxWidth: 480, alignment: .leading)
        }
    }
}

// MARK: - Admin enable sheet and header icon

@MainActor
public final class PsstWalkieEnableModel: ObservableObject {
    @Published public private(set) var isWorking = false
    @Published public var errorText: String?

    /// Turns the walkie-talkie on; on success the app opens the walkie room screen.
    public var enable: (() async -> Bool)?
    public var onCancel: (() -> Void)?

    public init() { }

    public func run() async {
        guard !isWorking, let enable else { return }
        isWorking = true
        errorText = nil
        if !(await enable()) {
            errorText = pttTr("walkie_enable_failed")
        }
        isWorking = false
    }
}

public struct PsstWalkieEnableSheet: View {
    @ObservedObject var model: PsstWalkieEnableModel

    public init(model: PsstWalkieEnableModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(pttTr("walkie_enable_title"))
                .font(.title3.weight(.semibold))
            Text(pttTr("walkie_enable_text"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let errorText = model.errorText {
                Text(errorText).foregroundStyle(.red)
            }
            Button {
                Task { await model.run() }
            } label: {
                Group {
                    if model.isWorking {
                        ProgressView()
                    } else {
                        Text(pttTr("walkie_enable"))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isWorking)
            Button(pttTr("walkie_cancel")) { model.onCancel?() }
                .disabled(model.isWorking)
        }
        .padding(24)
        .presentationDetents([.medium])
    }
}

/// The walkie-talkie icon in the room header.
public struct PsstWalkieHeaderButton: View {
    let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "antenna.radiowaves.left.and.right")
        }
        .accessibilityLabel(pttTr("ptt_title"))
        .help(pttTr("ptt_title"))
    }
}

/// The „Vysielačka“ button of a contact profile (A4).
public struct PsstWalkieProfileButton: View {
    let isWorking: Bool
    let action: () -> Void

    public init(isWorking: Bool, action: @escaping () -> Void) {
        self.isWorking = isWorking
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack {
                Label(pttTr("ptt_title"), systemImage: "antenna.radiowaves.left.and.right")
                Spacer()
                if isWorking { ProgressView() }
            }
        }
        .disabled(isWorking)
    }
}
