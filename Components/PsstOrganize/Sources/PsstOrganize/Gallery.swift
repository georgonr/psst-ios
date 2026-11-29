// PSST (L2-B): simulator gallery — every new screen with mock data, no network. The app shows these behind a debug
// launch argument and CI screenshots each one.
import SwiftUI

public enum PsstOrganizeGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        [
            ("organize.folder-tabs", "Folder tabs", AnyView(FolderTabsPreview())),
            ("organize.folders-manager", "Folders", AnyView(PsstFoldersManagerView(model: MockData.foldersModel()))),
            ("organize.folder-editor", "Folder editor", AnyView(PsstFolderEditorView(model: MockData.foldersModel().makeEditor(for: MockData.workFolder)))),
            ("organize.folder-editor-new", "New folder", AnyView(PsstFolderEditorView(model: MockData.foldersModel().makeEditor(for: nil)))),
            ("organize.chat-picker", "Folder chats", AnyView(NavigationStack {
                PsstChatPickerView(model: MockData.foldersModel().makeEditor(for: MockData.workFolder), mode: .include)
            })),
            ("organize.saved-pinned", "Saved pinned row", AnyView(SavedPinnedPreview())),
            ("organize.no-forward-admin", "No forwarding (admin)", AnyView(Form {
                PsstNoForwardSection(model: MockData.noForwardModel(enabled: true, canEdit: true))
            })),
            ("organize.no-forward-member", "No forwarding (member)", AnyView(Form {
                PsstNoForwardSection(model: MockData.noForwardModel(enabled: true, canEdit: false))
            })),
            ("organize.no-forward-menu", "Message menu, no forwarding", AnyView(NoForwardMenuPreview()))
        ]
    }
}

// MARK: - Mock data

@MainActor
enum MockData {
    static let chats: [PsstChatInfo] = [
        PsstChatInfo(id: "!saved:psst.pro", name: PsstOrganizeL10n.tr("org_saved_title"), kind: .group),
        PsstChatInfo(id: "!anna:psst.pro", name: "Anna", kind: .direct, isUnread: true),
        PsstChatInfo(id: "!peter:psst.pro", name: "Peter", kind: .direct),
        PsstChatInfo(id: "!team:psst.pro", name: "Team", kind: .group, isUnread: true),
        PsstChatInfo(id: "!family:psst.pro", name: "Family", kind: .group, isMuted: true),
        PsstChatInfo(id: "!news:psst.pro", name: "psst News", kind: .group, isUnread: true),
        PsstChatInfo(id: "!boss:psst.pro", name: "Boss", kind: .direct, isUnread: true)
    ]

    static let workFolder = PsstFolder(id: "work", name: "Work", emoji: "💼",
                                       includedRoomIDs: ["!boss:psst.pro"], includeGroups: true,
                                       excludedRoomIDs: ["!family:psst.pro"])
    static let unreadFolder = PsstFolder(id: "unread", name: "Unread", includeDirect: true, includeGroups: true,
                                         includeChannels: true, excludeRead: true)
    static let channelsFolder = PsstFolder(id: "channels", name: "Channels", emoji: "📣", includeChannels: true)

    static func foldersModel(selected: String? = nil) -> PsstFoldersModel {
        let defaults = UserDefaults(suiteName: "psst.organize.gallery") ?? .standard
        let cache = PsstChannelCache(defaults: defaults)
        cache.record(roomID: "!news:psst.pro", isChannel: true)
        let model = PsstFoldersModel(folderSet: PsstFolderSet(folders: [workFolder, unreadFolder, channelsFolder]),
                                     channelCache: cache)
        model.savedRoomID = "!saved:psst.pro"
        model.updateChats(chats)
        model.selectedFolderID = selected
        return model
    }

    static func noForwardModel(enabled: Bool, canEdit: Bool) -> PsstNoForwardSettingModel {
        let store = PsstNoForwardStore(defaults: UserDefaults(suiteName: "psst.organize.gallery") ?? .standard)
        store.apply(roomID: "!team:psst.pro", enabled: enabled, timestamp: 0)
        return PsstNoForwardSettingModel(roomID: "!team:psst.pro", canEdit: canEdit, store: store)
    }

    static func savedModel(exists: Bool) -> PsstSavedMessagesModel {
        PsstSavedMessagesModel(row: exists
            ? PsstSavedRowState(roomID: "!saved:psst.pro", lastMessage: "> Meeting moved to 15:00 — Anna · Team", lastMessageDate: .now)
            : PsstSavedRowState())
    }
}

// MARK: - Composite previews

private struct MockRoomRow: View {
    let chat: PsstChatInfo

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(Color.secondary.opacity(0.25))
                .frame(width: 52, height: 52)
                .overlay(Image(systemName: PsstChatPickerView.icon(for: chat.kind)).foregroundStyle(.secondary))
            Text(chat.name).font(.body.weight(chat.isUnread ? .semibold : .regular))
            Spacer()
            if chat.isUnread { Circle().fill(Color.accentColor).frame(width: 12, height: 12) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct FolderTabsPreview: View {
    @StateObject private var model = MockData.foldersModel(selected: "work")

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                PsstFolderTabsView(model: model)
                Divider().padding(.top, 8)
                ForEach(model.chats.filter { model.filterRoomIDs?.contains($0.id) ?? ($0.kind != .saved) }) { chat in
                    MockRoomRow(chat: chat)
                }
            }
        }
    }
}

private struct SavedPinnedPreview: View {
    @StateObject private var saved = MockData.savedModel(exists: true)
    @StateObject private var notYet = MockData.savedModel(exists: false)

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                PsstSavedMessagesRow(model: saved)
                Divider()
                ForEach(MockData.chats.dropFirst().prefix(4)) { MockRoomRow(chat: $0) }
                Divider().padding(.vertical, 24)
                PsstSavedMessagesRow(model: notYet)
            }
        }
    }
}

/// What the long-press menu of a message looks like in a room with no-forwarding on: reply, react, pin, copy link
/// stay; forward, copy, save, translate and "Save to Saved" are gone, and the notice explains why.
private struct NoForwardMenuPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(["arrowshape.turn.up.left", "pin", "link", "exclamationmark.bubble"], id: \.self) { icon in
                HStack(spacing: 16) {
                    Image(systemName: icon).frame(width: 24)
                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.25)).frame(width: 120, height: 12)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            Divider()
            PsstNoForwardMenuNotice()
            Spacer()
        }
        .padding(.top, 24)
    }
}
