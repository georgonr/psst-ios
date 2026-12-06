// PSST (R-2701): "Nová komunita" — name, description, icon, access; creates the space and its announcements channel.
import PhotosUI
import SwiftUI

@MainActor
public final class PsstCommunityCreateViewModel: ObservableObject {
    @Published public var name = ""
    @Published public var description = ""
    @Published public var access: PsstCommunityAccess = .anyoneWithLink
    @Published public var iconData: Data?
    @Published public private(set) var isCreating = false
    @Published public var errorMessage: String?
    @Published public private(set) var created: PsstCreatedCommunity?

    private weak var backend: PsstCommunityBackend?
    private let ownUserID: String
    /// Called with the new community after a successful creation.
    public var onCreated: ((PsstCreatedCommunity) -> Void)?

    public init(backend: PsstCommunityBackend?, ownUserID: String) {
        self.backend = backend
        self.ownUserID = ownUserID
    }

    public var canCreate: Bool {
        !isCreating && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= PsstCommunitySpecs.maxNameLength
    }

    public func create() async {
        guard canCreate, let backend else { return }
        isCreating = true
        defer { isCreating = false }
        var avatarURL: String?
        if let iconData {
            avatarURL = await backend.uploadImage(iconData, mimeType: Self.mimeType(of: iconData))
        }
        let request = PsstCommunityCreationRequest(name: name, description: description, access: access,
                                                   creatorUserID: ownUserID, avatarURL: avatarURL)
        switch await PsstCommunityCreationFlow.create(request, backend: backend) {
        case .success(let community):
            created = community
            onCreated?(community)
        case .failure(.announcementsFailed(let spaceID)), .failure(.linkingFailed(let spaceID)):
            errorMessage = communitiesTr("community_create_failed_announcements")
            // The space exists: still open it.
            let partial = PsstCreatedCommunity(spaceID: spaceID, announcementsRoomID: "", link: nil)
            created = partial
        case .failure:
            errorMessage = communitiesTr("community_create_failed")
        }
    }

    /// Finishes after the "announcements failed" alert: opens the space that was created.
    public func acknowledgeError() {
        errorMessage = nil
        if let created { onCreated?(created) }
    }

    static func mimeType(of data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if data.count > 12, data[8..<12] == Data("WEBP".utf8) { return "image/webp" }
        if data.count > 12, data[4..<8] == Data("ftyp".utf8) { return "image/heic" }
        return "image/jpeg"
    }
}

public struct PsstCommunityCreateView: View {
    @ObservedObject var model: PsstCommunityCreateViewModel
    @State private var photo: PhotosPickerItem?
    let onCancel: () -> Void

    public init(model: PsstCommunityCreateViewModel, onCancel: @escaping () -> Void) {
        self.model = model
        self.onCancel = onCancel
    }

    public var body: some View {
        // The picker label is a Sendable closure: no main actor state inside.
        let iconTitle = model.iconData == nil ? communitiesTr("community_create_icon") : communitiesTr("community_create_icon_change")
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        PsstCommunityIconPreview(data: model.iconData, name: model.name)
                        PhotosPicker(selection: $photo, matching: .images) {
                            Text(iconTitle)
                        }
                    }
                    TextField(communitiesTr("community_create_name"), text: $model.name)
                    TextField(communitiesTr("community_create_description"), text: $model.description, axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text(communitiesTr("community_create_intro"))
                }

                Section {
                    Picker(communitiesTr("community_create_access"), selection: $model.access) {
                        Text(communitiesTr("community_access_link")).tag(PsstCommunityAccess.anyoneWithLink)
                        Text(communitiesTr("community_access_approval")).tag(PsstCommunityAccess.onApproval)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text(communitiesTr("community_create_access"))
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.access == .anyoneWithLink ? communitiesTr("community_access_link_footer") : communitiesTr("community_access_approval_footer"))
                        Text(communitiesTr("community_create_footer"))
                    }
                }

                if model.isCreating {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(communitiesTr("community_creating"))
                        }
                    }
                }
            }
            .navigationTitle(communitiesTr("community_create_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(communitiesTr("action_cancel"), action: onCancel)
                        .disabled(model.isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(communitiesTr("action_create")) { Task { await model.create() } }
                        .disabled(!model.canCreate)
                }
            }
            .interactiveDismissDisabled(model.isCreating)
            .task(id: photo) {
                guard let photo else { return }
                model.iconData = try? await photo.loadTransferable(type: Data.self)
            }
            .alert(communitiesTr("community_create_title"),
                   isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.acknowledgeError() } }),
                   actions: { Button(communitiesTr("action_ok")) { model.acknowledgeError() } },
                   message: { Text(model.errorMessage ?? "") })
        }
    }
}

/// The community icon: the picked image, or the first letter of the name.
struct PsstCommunityIconPreview: View {
    let data: Data?
    let name: String

    var body: some View {
        Group {
            #if canImport(UIKit)
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                PsstCommunityInitial(name: name)
            }
            #else
            PsstCommunityInitial(name: name)
            #endif
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(communitiesTr("community"))
    }
}

struct PsstCommunityInitial: View {
    let name: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(0.2))
            if let initial = name.trimmingCharacters(in: .whitespaces).first {
                Text(String(initial).uppercased())
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "person.3")
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}
