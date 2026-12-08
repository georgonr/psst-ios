// PSST (R-2701-IOS C): iPhone navigation — the bottom bar (Rozhovory · Kanály · Vysielačka · LoRa), the „+“ menu of the
// chat list and the „Kanály“ tab (my communities and the channels outside them). The app (UserSessionFlowCoordinator,
// HomeScreen, SpacesScreen, PsstHomeTabsGlue.swift) only wires these to its coordinators.
import Foundation
import SwiftUI

// MARK: - Bottom bar

public enum PsstHomeTab: String, CaseIterable, Sendable {
    case chats
    case channels
    case walkie
    case lora

    /// The tabs of the bottom bar, in order. LoRa (psst lab, Meshtastic over Bluetooth) has no feature flag: it is
    /// always available, so the bar always has four items.
    public static func bar(showsLoRa: Bool = true) -> [PsstHomeTab] {
        allCases.filter { $0 != .lora || showsLoRa }
    }

    /// Element's global search is a tab with the `.search` role. iOS 26 detaches it from the bar (a separate search
    /// button), older systems would make it a fifth item; there the chat list keeps its own search field instead.
    public static func showsSearchTab(globalSearchEnabled: Bool, searchDetachesFromBar: Bool) -> Bool {
        globalSearchEnabled && searchDetachesFromBar
    }

    public var title: String {
        switch self {
        case .chats: PsstOrganizeL10n.tr("home_tab_chats")
        case .channels: PsstOrganizeL10n.tr("home_tab_channels")
        case .walkie: PsstOrganizeL10n.tr("home_tab_walkie")
        case .lora: PsstOrganizeL10n.tr("home_tab_lora")
        }
    }

    /// SF Symbol of the tab; nil = the app's own (Compound) icon.
    public var systemImage: String? {
        switch self {
        case .chats: nil
        case .channels: "megaphone"
        case .walkie: "antenna.radiowaves.left.and.right"
        case .lora: "point.3.connected.trianglepath.dotted"
        }
    }
}

// MARK: - „+“ of the chat list

public enum PsstHomeAddAction: String, CaseIterable, Sendable {
    case chat
    case group
    case channel
    case community
    case walkie

    public var title: String {
        switch self {
        case .chat: PsstOrganizeL10n.tr("home_add_chat")
        case .group: PsstOrganizeL10n.tr("home_add_group")
        case .channel: PsstOrganizeL10n.tr("home_add_channel")
        case .community: PsstOrganizeL10n.tr("home_add_community")
        case .walkie: PsstOrganizeL10n.tr("home_add_walkie")
        }
    }

    public var systemImage: String {
        switch self {
        case .chat: "person"
        case .group: "person.3"
        case .channel: "megaphone"
        case .community: "building.2"
        case .walkie: "antenna.radiowaves.left.and.right"
        }
    }

    /// Accessibility label of the „+“ button itself.
    public static var menuLabel: String { PsstOrganizeL10n.tr("home_add") }
}

/// The „+“ menu: new chat, group, channel, community and walkie-talkie.
public struct PsstHomeAddMenu<Label: View>: View {
    let actions: [PsstHomeAddAction]
    let perform: (PsstHomeAddAction) -> Void
    let label: () -> Label

    public init(actions: [PsstHomeAddAction] = PsstHomeAddAction.allCases,
                perform: @escaping (PsstHomeAddAction) -> Void,
                @ViewBuilder label: @escaping () -> Label) {
        self.actions = actions
        self.perform = perform
        self.label = label
    }

    public var body: some View {
        Menu {
            ForEach(actions, id: \.self) { action in
                Button {
                    perform(action)
                } label: {
                    SwiftUI.Label(action.title, systemImage: action.systemImage)
                }
            }
        } label: {
            label()
        }
        .accessibilityLabel(PsstHomeAddAction.menuLabel)
    }
}

// MARK: - „Kanály“ tab

/// The rooms of my joined communities (the app fills it from the space service); their channels are shown inside the
/// community, so the channel list of the tab leaves them out.
@MainActor
public final class PsstChannelsTabModel: ObservableObject {
    public static let shared = PsstChannelsTabModel()

    @Published public var communityRoomIDs: Set<String> = []

    public init() { }
}

public enum PsstChannelsTabList {
    /// The joined channels outside my communities: unread first, then by name.
    public static func channels(in chats: [PsstChatInfo], excluding communityRoomIDs: Set<String>) -> [PsstChatInfo] {
        chats
            .filter { $0.kind == .channel && $0.isJoined && !communityRoomIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.isUnread != rhs.isUnread { return lhs.isUnread }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    public static var communitiesHeader: String { PsstOrganizeL10n.tr("channels_tab_communities") }
    public static var channelsHeader: String { PsstOrganizeL10n.tr("channels_tab_channels") }
    public static var channelsFooter: String { PsstOrganizeL10n.tr("channels_tab_channels_footer") }
    public static var emptyTitle: String { PsstOrganizeL10n.tr("channels_tab_empty") }
}

/// A section title of the „Kanály“ tab (grows with the text size, marked as a header for VoiceOver).
public struct PsstHomeSectionHeader: View {
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// „Kanály“: the channels outside my communities; nothing when there are none.
public struct PsstChannelsTabSection: View {
    @ObservedObject var folders: PsstFoldersModel
    @ObservedObject var model: PsstChannelsTabModel
    let onOpen: (String) -> Void

    public init(folders: PsstFoldersModel, model: PsstChannelsTabModel = .shared, onOpen: @escaping (String) -> Void) {
        self.folders = folders
        self.model = model
        self.onOpen = onOpen
    }

    public var body: some View {
        let channels = PsstChannelsTabList.channels(in: folders.chats, excluding: model.communityRoomIDs)
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                PsstHomeSectionHeader(PsstChannelsTabList.channelsHeader)
                ForEach(channels) { chat in
                    Button {
                        onOpen(chat.id)
                    } label: {
                        PsstChannelsTabRow(chat: chat)
                    }
                    .buttonStyle(.plain)
                }
                Text(PsstChannelsTabList.channelsFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
    }
}

struct PsstChannelsTabRow: View {
    let chat: PsstChatInfo

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "megaphone.fill")
                .font(.body)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.accentColor.opacity(0.15)))
                .accessibilityHidden(true)
            Text(chat.name)
                .font(.body.weight(chat.isUnread ? .semibold : .regular))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if chat.isUnread {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
                    .accessibilityLabel(PsstOrganizeL10n.tr("channels_tab_unread"))
            }
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
