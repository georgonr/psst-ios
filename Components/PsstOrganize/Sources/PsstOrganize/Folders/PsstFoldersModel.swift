// PSST (L2-B): view models of the folder tabs and the folder editor.
//
// The app feeds `PsstFoldersModel` with the chats of the room list (`updateChats`) and the account data
// (`applyRemote`), and plugs in persistence (`persist`, writes `eu.macet.psst.folders`) and channel detection
// (`channelLookup`, reads the `eu.macet.psst.channel` state). The home screen observes `filterRoomIDs`: nil means
// "All", otherwise the room list shows exactly those rooms (Rust SDK `identifiers` filter, combined with the usual
// filter chips).
import Combine
import Foundation

@MainActor
public final class PsstFoldersModel: ObservableObject {
    @Published public private(set) var folderSet: PsstFolderSet
    /// nil = the "All" tab.
    @Published public var selectedFolderID: String? {
        didSet { recomputeFilter() }
    }
    @Published public private(set) var chats: [PsstChatInfo] = []
    /// The room IDs the room list must show, nil for "All".
    @Published public private(set) var filterRoomIDs: Set<String>?
    @Published public var isManaging = false
    @Published public var errorMessage: String?

    /// Writes the encoded folder set to the account data; returns success.
    public var persist: ((String) async -> Bool)?
    /// Whether a room is a channel (has `eu.macet.psst.channel` state); nil when it couldn't be determined.
    public var channelLookup: ((String) async -> Bool?)?

    /// PSST (R-2701-IOS C): the „Kanály“ tab lists every channel, so channels are detected even without a folder that
    /// uses the channel rule (each room is still looked up once per app run, see ``PsstChannelCache``).
    public var detectsAllChannels = false {
        didSet { if detectsAllChannels, !oldValue { checkChannelsIfNeeded() } }
    }

    public var savedRoomID: String? {
        didSet { if oldValue != savedRoomID { reclassify() } }
    }

    private var rawChats: [PsstChatInfo] = []
    private let channelCache: PsstChannelCache
    private var channelCheckTask: Task<Void, Never>?
    private var pendingLocalWrites = 0

    public init(folderSet: PsstFolderSet = PsstFolderSet(), channelCache: PsstChannelCache = .shared) {
        self.folderSet = folderSet
        self.channelCache = channelCache
    }

    // MARK: Reading

    public var folders: [PsstFolder] { folderSet.folders }
    public var isReadOnly: Bool { folderSet.isReadOnly }

    public var selectedFolder: PsstFolder? {
        selectedFolderID.flatMap { id in folderSet.folders.first { $0.id == id } }
    }

    /// Number of unread chats in a folder (the badge on its tab).
    public func unreadCount(in folder: PsstFolder) -> Int {
        chats.filter { $0.isUnread && folder.contains($0) }.count
    }

    public func chatCount(in folder: PsstFolder) -> Int {
        chats.filter { folder.contains($0) }.count
    }

    // MARK: Input from the app

    /// The joined rooms of the room list (kind `.group` for every non-DM room; channels are detected here).
    public func updateChats(_ newChats: [PsstChatInfo]) {
        rawChats = newChats
        reclassify()
        checkChannelsIfNeeded()
    }

    /// The account data content (nil = none set). Ignored while a local change is being written, so that the
    /// echo of an older state can't flash back.
    public func applyRemote(json: String?) {
        guard pendingLocalWrites == 0 else { return }
        let decoded: PsstFolderSet = if let json, let set = try? PsstFolderSet.decode(json) { set } else { PsstFolderSet() }
        guard decoded != folderSet else { return }
        folderSet = decoded
        if let selectedFolderID, !decoded.folders.contains(where: { $0.id == selectedFolderID }) {
            self.selectedFolderID = nil
        }
        recomputeFilter()
        checkChannelsIfNeeded()
    }

    // MARK: Editing

    public func save(_ folder: PsstFolder) {
        var set = folderSet
        set.upsert(folder)
        commit(set)
    }

    public func delete(id: String) {
        var set = folderSet
        set.delete(id: id)
        if selectedFolderID == id { selectedFolderID = nil }
        commit(set)
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var set = folderSet
        set.move(fromOffsets: source, toOffset: destination)
        commit(set)
    }

    /// Telegram-like suggestions offered while there are few folders.
    public var suggestions: [PsstFolder] {
        let all: [PsstFolder] = [
            PsstFolder(id: "suggested.unread", name: PsstOrganizeL10n.tr("org_folder_suggest_unread"),
                       includeDirect: true, includeGroups: true, includeChannels: true, excludeRead: true),
            PsstFolder(id: "suggested.direct", name: PsstOrganizeL10n.tr("org_folder_suggest_direct"), includeDirect: true),
            PsstFolder(id: "suggested.groups", name: PsstOrganizeL10n.tr("org_folder_suggest_groups"), includeGroups: true),
            PsstFolder(id: "suggested.channels", name: PsstOrganizeL10n.tr("org_folder_suggest_channels"), includeChannels: true)
        ]
        let existingNames = Set(folderSet.folders.map { $0.name.lowercased() })
        return all.filter { !existingNames.contains($0.name.lowercased()) }
    }

    public func addSuggestion(_ suggestion: PsstFolder) {
        var folder = suggestion
        folder.id = UUID().uuidString
        save(folder)
    }

    public func makeEditor(for folder: PsstFolder?) -> PsstFolderEditorModel {
        PsstFolderEditorModel(folder: folder, chats: chats) { [weak self] in self?.save($0) }
    }

    // MARK: Private

    private func commit(_ set: PsstFolderSet) {
        guard !folderSet.isReadOnly else {
            errorMessage = PsstOrganizeL10n.tr("org_folders_read_only")
            return
        }
        let previous = folderSet
        folderSet = set
        recomputeFilter()
        checkChannelsIfNeeded()

        guard let persist else { return }
        pendingLocalWrites += 1
        let json = set.encoded()
        Task {
            let ok = await persist(json)
            pendingLocalWrites -= 1
            if !ok {
                folderSet = previous
                recomputeFilter()
                errorMessage = PsstOrganizeL10n.tr("org_folders_save_failed")
            }
        }
    }

    private func reclassify() {
        let channels = channelCache.channelRoomIDs
        chats = rawChats.map { chat in
            var chat = chat
            if chat.id == savedRoomID {
                chat.kind = .saved
            } else if chat.kind == .group, channels.contains(chat.id) {
                chat.kind = .channel
            }
            return chat
        }
        recomputeFilter()
    }

    private func recomputeFilter() {
        let newValue = selectedFolder.map { $0.roomIDs(in: chats) }
        if newValue != filterRoomIDs { filterRoomIDs = newValue }
    }

    private func checkChannelsIfNeeded() {
        guard channelCheckTask == nil, let channelLookup,
              detectsAllChannels || folderSet.folders.contains(where: \.usesChannelRule) else { return }
        let candidates = rawChats.filter { $0.kind == .group && $0.id != savedRoomID && !channelCache.wasChecked($0.id) }.map(\.id)
        guard !candidates.isEmpty else { return }

        channelCheckTask = Task { [weak self] in
            for roomID in candidates {
                guard !Task.isCancelled, let self else { return }
                if let isChannel = await channelLookup(roomID) {
                    self.channelCache.record(roomID: roomID, isChannel: isChannel)
                }
            }
            guard let self else { return }
            self.channelCheckTask = nil
            self.reclassify()
        }
    }
}

/// Which rooms are channels. Channel IDs persist (UserDefaults) so that folders are right at once after a launch;
/// each room is re-checked once per app run.
public final class PsstChannelCache: @unchecked Sendable {
    public static let shared = PsstChannelCache(defaults: .standard)

    private static let defaultsKey = "psstChannelRoomIDs"
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var channels: Set<String>
    private var checked: Set<String> = []

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        channels = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    public var channelRoomIDs: Set<String> { lock.withLock { channels } }

    public func wasChecked(_ roomID: String) -> Bool { lock.withLock { checked.contains(roomID) } }

    public func record(roomID: String, isChannel: Bool) {
        let snapshot = lock.withLock { () -> [String] in
            checked.insert(roomID)
            if isChannel { channels.insert(roomID) } else { channels.remove(roomID) }
            return Array(channels).sorted()
        }
        defaults.set(snapshot, forKey: Self.defaultsKey)
    }
}

// MARK: - Editor

@MainActor
public final class PsstFolderEditorModel: ObservableObject, Identifiable {
    @Published public var draft: PsstFolder
    public let isNew: Bool
    public let chats: [PsstChatInfo]
    private let onSave: (PsstFolder) -> Void

    public nonisolated var id: String { folderID }
    private nonisolated let folderID: String

    public init(folder: PsstFolder?, chats: [PsstChatInfo], onSave: @escaping (PsstFolder) -> Void) {
        let draft = folder ?? PsstFolder(name: "")
        self.draft = draft
        folderID = draft.id
        isNew = folder == nil
        self.chats = chats.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.onSave = onSave
    }

    public var canSave: Bool { draft.isValid }

    /// Why the folder can't be saved yet (shown under the form).
    public var validationMessage: String? {
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return PsstOrganizeL10n.tr("org_editor_need_name") }
        if !draft.hasInclusionRule { return PsstOrganizeL10n.tr("org_editor_need_rule") }
        return nil
    }

    public var matchingChats: [PsstChatInfo] { chats.filter { draft.contains($0) } }

    public func name(of roomID: String) -> String {
        chats.first { $0.id == roomID }?.name ?? roomID
    }

    public func isIncluded(_ roomID: String) -> Bool { draft.includedRoomIDs.contains(roomID) }
    public func isExcluded(_ roomID: String) -> Bool { draft.excludedRoomIDs.contains(roomID) }

    /// A chat is either included or excluded explicitly, never both.
    public func toggleIncluded(_ roomID: String) {
        if let index = draft.includedRoomIDs.firstIndex(of: roomID) {
            draft.includedRoomIDs.remove(at: index)
        } else {
            draft.includedRoomIDs.append(roomID)
            draft.excludedRoomIDs.removeAll { $0 == roomID }
        }
    }

    public func toggleExcluded(_ roomID: String) {
        if let index = draft.excludedRoomIDs.firstIndex(of: roomID) {
            draft.excludedRoomIDs.remove(at: index)
        } else {
            draft.excludedRoomIDs.append(roomID)
            draft.includedRoomIDs.removeAll { $0 == roomID }
        }
    }

    @discardableResult
    public func save() -> Bool {
        guard canSave else { return false }
        var folder = draft
        folder.name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        folder.emoji = folder.emoji.map { String($0.trimmingCharacters(in: .whitespaces).prefix(1)) }.flatMap { $0.isEmpty ? nil : $0 }
        onSave(folder)
        return true
    }
}
