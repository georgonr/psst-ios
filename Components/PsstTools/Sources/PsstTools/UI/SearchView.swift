// PSST (L2-D): search screen over the on-device index — query, filters (chat, sender, type), results that open
// the message in its room.
import SwiftUI

@MainActor
public final class PsstSearchModel: ObservableObject {
    @Published public var query: String
    @Published public var filter: SearchFilter
    @Published public private(set) var hits: [SearchHit] = []
    @Published public private(set) var rooms: [(id: String, name: String)] = []
    @Published public private(set) var senders: [(id: String, name: String)] = []
    @Published public private(set) var indexedCount = 0
    @Published public var isBackfillEnabled: Bool {
        didSet { onBackfillChanged?(isBackfillEnabled) }
    }

    /// Fixed chat (opened from a room): the chat filter can't be changed.
    public let fixedRoomID: String?
    let index: MessageSearching?
    var onBackfillChanged: (@MainActor (Bool) -> Void)?
    var onWipe: (@MainActor () -> Void)?
    private var task: Task<Void, Never>?

    public init(index: MessageSearching?, query: String = "", roomID: String? = nil, isBackfillEnabled: Bool = false,
                onBackfillChanged: (@MainActor (Bool) -> Void)? = nil, onWipe: (@MainActor () -> Void)? = nil) {
        self.index = index
        self.query = query
        fixedRoomID = roomID
        filter = SearchFilter(roomID: roomID)
        self.isBackfillEnabled = isBackfillEnabled
        self.onBackfillChanged = onBackfillChanged
        self.onWipe = onWipe
        reloadFacets()
        runNow()
    }

    public var roomName: String? {
        filter.roomID.flatMap { id in rooms.first { $0.id == id }?.name }
    }

    public var senderName: String? {
        filter.senderID.flatMap { id in senders.first { $0.id == id }?.name }
    }

    public func reloadFacets() {
        guard let index else { return }
        rooms = index.rooms()
        senders = index.senders(roomID: filter.roomID)
        indexedCount = index.count()
    }

    /// Debounced search.
    public func changed() {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.runNow()
        }
    }

    public func runNow() {
        guard let index else {
            hits = []
            return
        }
        hits = index.search(query, filter: filter, limit: 100, offset: 0)
    }

    public func setRoom(_ roomID: String?) {
        guard fixedRoomID == nil else { return }
        filter.roomID = roomID
        if let sender = filter.senderID, let index, !index.senders(roomID: roomID).contains(where: { $0.id == sender }) {
            filter.senderID = nil
        }
        reloadFacets()
        runNow()
    }

    public func setSender(_ senderID: String?) {
        filter.senderID = senderID
        runNow()
    }

    public func setCategory(_ category: SearchCategory) {
        filter.category = category
        runNow()
    }

    public func wipe() {
        onWipe?()
        index?.wipe()
        reloadFacets()
        runNow()
    }
}

public struct PsstSearchView: View {
    /// Owned by the view: a parent that re-renders (e.g. a `.sheet` content closure) doesn't reset the search.
    @StateObject var model: PsstSearchModel
    let onOpen: @MainActor (_ roomID: String, _ eventID: String) -> Void
    let onClose: () -> Void

    @State private var showSettings = false

    public init(model: @autoclosure @escaping () -> PsstSearchModel, onOpen: @escaping @MainActor (String, String) -> Void,
                onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model())
        self.onOpen = onOpen
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField(tr("search_placeholder"), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .onChange(of: model.query) { model.changed() }
                filters
                results
            }
            .navigationTitle(tr("search_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("action_close"), action: onClose)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel(tr("search_settings"))
                }
            }
            .sheet(isPresented: $showSettings) { settings }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.fixedRoomID == nil {
                    Menu {
                        Button(tr("search_all_chats")) { model.setRoom(nil) }
                        ForEach(model.rooms, id: \.id) { room in
                            Button(room.name) { model.setRoom(room.id) }
                        }
                    } label: {
                        chip(model.roomName ?? tr("search_filter_chat"), systemImage: "bubble.left.and.bubble.right", active: model.filter.roomID != nil)
                    }
                } else {
                    chip(model.roomName ?? tr("search_this_chat"), systemImage: "bubble.left.and.bubble.right", active: true)
                }
                Menu {
                    Button(tr("search_all_senders")) { model.setSender(nil) }
                    ForEach(model.senders, id: \.id) { sender in
                        Button(sender.name) { model.setSender(sender.id) }
                    }
                } label: {
                    chip(model.senderName ?? tr("search_filter_sender"), systemImage: "person", active: model.filter.senderID != nil)
                }
                ForEach(SearchCategory.allCases) { category in
                    Button { model.setCategory(category) } label: {
                        chip(category.title, systemImage: nil, active: model.filter.category == category && category != .all)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func chip(_ title: String, systemImage: String?, active: Bool) -> some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title).lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(active ? Color.white : Color.primary)
        .background(Capsule().fill(active ? Color.accentColor : Color.gray.opacity(0.15)))
    }

    @ViewBuilder
    private var results: some View {
        List {
            if model.hits.isEmpty {
                Text(model.query.isEmpty && model.filter.isEmpty ? tr("search_hint") : tr("search_no_results"))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.hits) { hit in
                Button { onOpen(hit.message.roomID, hit.message.eventID) } label: { row(hit) }
                    .buttonStyle(.plain)
            }
            Section {
                EmptyView()
            } footer: {
                Text(tr("search_footer", model.indexedCount))
            }
        }
        .listStyle(.plain)
    }

    private func row(_ hit: SearchHit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(hit.message.roomName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text(hit.message.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                if let icon = icon(for: hit.message.kind) { Image(systemName: icon).foregroundStyle(.secondary) }
                Text(hit.message.senderName).font(.caption).foregroundStyle(.secondary)
            }
            Text(hit.snippet.attributed).font(.body).lineLimit(3)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func icon(for kind: IndexedMessageKind) -> String? {
        switch kind {
        case .image, .sticker: "photo"
        case .video: "video"
        case .audio, .voice: "waveform"
        case .file: "doc"
        case .location: "mappin"
        case .poll: "chart.bar"
        case .text, .notice, .emote: nil
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(tr("search_backfill"), isOn: $model.isBackfillEnabled)
                } footer: {
                    Text(tr("search_backfill_footer", psstToolsAppName))
                }
                Section {
                    LabeledContent(tr("search_indexed_count"), value: "\(model.indexedCount)")
                    Button(tr("search_wipe"), role: .destructive) { model.wipe() }
                } footer: {
                    Text(tr("search_storage_footer"))
                }
            }
            .navigationTitle(tr("search_settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("action_close")) { showSettings = false }
                }
            }
        }
    }
}
