// PSST (R-2701): community screen pieces (child rows, section headers, new group) and the "Komunity" chat list filter.
import SwiftUI

// MARK: - Community screen

/// A child row with its one-tap button ("Otvoriť", "Pridať sa", "Požiadať o vstup", "Žiadosť odoslaná").
public struct PsstCommunityChildRow: View {
    let child: PsstCommunityChild
    let isWorking: Bool
    let onAction: (PsstCommunityChildAction) -> Void

    public init(child: PsstCommunityChild, isWorking: Bool = false, onAction: @escaping (PsstCommunityChildAction) -> Void) {
        self.child = child
        self.isWorking = isWorking
        self.onAction = onAction
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: child.isChannel ? "megaphone" : "bubble.left.and.bubble.right")
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(verbatim: "\(child.isChannel ? communitiesTr("community_child_channel") : communitiesTr("community_child_group")) · \(communitiesPlural("community_members", child.memberCount))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            PsstCommunityChildButton(action: child.action, isWorking: isWorking) { onAction(child.action) }
        }
        .contentShape(Rectangle())
    }
}

/// The button alone (also used by the app's space room cells).
public struct PsstCommunityChildButton: View {
    let action: PsstCommunityChildAction
    let isWorking: Bool
    let onTap: () -> Void

    public init(action: PsstCommunityChildAction, isWorking: Bool, onTap: @escaping () -> Void) {
        self.action = action
        self.isWorking = isWorking
        self.onTap = onTap
    }

    public var body: some View {
        if isWorking {
            ProgressView()
        } else if let title = action.title {
            switch action {
            case .pending:
                Text(title).font(.footnote).foregroundStyle(.secondary)
            default:
                Button(title, action: onTap)
                    .buttonStyle(.borderless)
                    .font(.body)
            }
        }
    }
}

/// "Oznámenia", "Vaše skupiny a kanály", "Ďalšie skupiny a kanály v tejto komunite".
public struct PsstCommunitySectionHeader: View {
    public enum Kind: Sendable {
        case announcements
        case joined
        case others
    }

    let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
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

    private var title: String {
        switch kind {
        case .announcements: communitiesTr("community_announcements")
        case .joined: communitiesTr("community_your_rooms")
        case .others: communitiesTr("community_other_rooms")
        }
    }
}

// MARK: - New group

@MainActor
public final class PsstCommunityGroupCreateViewModel: ObservableObject {
    @Published public var name = ""
    @Published public var topic = ""
    @Published public var visibility: PsstCommunityGroupVisibility = .members
    @Published public private(set) var isCreating = false
    @Published public var errorMessage: String?

    private weak var backend: PsstCommunityBackend?
    private let spaceID: String
    public var onCreated: ((String) -> Void)?

    public init(backend: PsstCommunityBackend?, spaceID: String) {
        self.backend = backend
        self.spaceID = spaceID
    }

    public var canCreate: Bool { !isCreating && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func create() async {
        guard canCreate, let backend else { return }
        isCreating = true
        defer { isCreating = false }
        if let roomID = await PsstCommunityChildren.createGroup(name: name, topic: topic, visibility: visibility, spaceID: spaceID, backend: backend) {
            onCreated?(roomID)
        } else {
            errorMessage = communitiesTr("community_group_failed")
        }
    }
}

public struct PsstCommunityGroupCreateView: View {
    @ObservedObject var model: PsstCommunityGroupCreateViewModel
    let onCancel: () -> Void

    public init(model: PsstCommunityGroupCreateViewModel, onCancel: @escaping () -> Void) {
        self.model = model
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(communitiesTr("community_group_name"), text: $model.name)
                    TextField(communitiesTr("community_group_topic"), text: $model.topic, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    Picker(communitiesTr("community_group_visibility"), selection: $model.visibility) {
                        Text(communitiesTr("community_group_members")).tag(PsstCommunityGroupVisibility.members)
                        Text(communitiesTr("community_group_approval")).tag(PsstCommunityGroupVisibility.onApproval)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text(communitiesTr("community_group_visibility"))
                } footer: {
                    Text(model.visibility == .members ? communitiesTr("community_group_members_footer") : communitiesTr("community_group_approval_footer"))
                }
            }
            .navigationTitle(communitiesTr("community_group_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(communitiesTr("action_cancel"), action: onCancel).disabled(model.isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isCreating {
                        ProgressView()
                    } else {
                        Button(communitiesTr("action_create")) { Task { await model.create() } }
                            .disabled(!model.canCreate)
                    }
                }
            }
            .alert(communitiesTr("community_group_title"),
                   isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
                   actions: { Button(communitiesTr("action_ok")) { model.errorMessage = nil } },
                   message: { Text(model.errorMessage ?? "") })
        }
    }
}

// MARK: - "Komunity" filter of the chat list

public struct PsstCommunitiesListView: View {
    @ObservedObject var model: PsstCommunitiesListModel

    public init(model: PsstCommunitiesListModel) {
        self.model = model
    }

    public var body: some View {
        LazyVStack(spacing: 0) {
            if model.items.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "person.3")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(communitiesTr("communities_empty"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            }
            ForEach(model.items) { item in
                Button { model.open?(item.id) } label: {
                    PsstCommunityListRow(item: item)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 80)
            }
            if let create = model.create {
                Button(action: create) {
                    Label(communitiesTr("communities_create"), systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
    }
}

struct PsstCommunityListRow: View {
    let item: PsstCommunityListItem

    var body: some View {
        HStack(spacing: 16) {
            PsstCommunityInitial(name: item.name)
                .frame(width: 48, height: 48)
            Text(item.name)
                .font(.body.weight(item.unreadCount > 0 ? .semibold : .regular))
                .lineLimit(1)
            Spacer()
            if item.unreadCount > 0 {
                Text(verbatim: "\(item.unreadCount)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(item.hasMentions ? Color.red : Color.accentColor))
                    .accessibilityLabel(communitiesTr("communities_unread_a11y", item.unreadCount))
            }
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// The "Komunity" chip above the chat list.
public struct PsstCommunitiesFilterChip: View {
    @ObservedObject var home: PsstCommunitiesHome

    public init(home: PsstCommunitiesHome = .shared) {
        self.home = home
    }

    public var body: some View {
        Button {
            home.isShowingCommunities.toggle()
        } label: {
            Label(communitiesTr("communities"), systemImage: "person.3")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                // PSST (R-2701-UX B1): like the other filter chips. Unselected: primary text on the page (≥ 15:1) with a
                // 50 % primary outline (3.9:1 light, 5:1 dark; the old 15 % grey fill was 1.2:1); selected: inverted.
                .foregroundStyle(home.isShowingCommunities ? AnyShapeStyle(.background) : AnyShapeStyle(Color.primary))
                .background(Capsule().fill(home.isShowingCommunities ? Color.primary : Color.clear))
                .overlay(Capsule().strokeBorder(home.isShowingCommunities ? Color.primary : Color.primary.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(home.isShowingCommunities ? .isSelected : [])
    }
}
