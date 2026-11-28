// PSST (L2-F): "Edit name / Upraviť meno" in a person's profile (room member details, user profile).
import Combine
import SwiftUI

@MainActor
public final class PsstNicknameProfileModel: ObservableObject {
    public let userID: String
    /// The name the person chose (their display name), shown under the custom one.
    @Published public private(set) var originalName: String?
    @Published public private(set) var nickname: String?
    @Published public private(set) var status: PsstNicknameSyncStatus
    @Published public var isEditing = false
    @Published public var draft = ""

    private let store: PsstNicknameStore
    private let save: (String?) -> Void
    private var cancellables = Set<AnyCancellable>()

    /// - Parameters:
    ///   - save: applies the edit (nil = restore the original name); the app passes PsstNicknameSync.setNickname.
    public init(userID: String, originalName: String?, store: PsstNicknameStore = .shared,
                statusPublisher: AnyPublisher<PsstNicknameSyncStatus, Never>? = nil,
                initialStatus: PsstNicknameSyncStatus = .idle,
                save: @escaping (String?) -> Void) {
        self.userID = userID
        self.store = store
        self.save = save
        status = initialStatus
        nickname = store.nickname(for: userID)
        self.originalName = Self.clean(originalName) ?? store.originalName(for: userID)

        NotificationCenter.default.publisher(for: PsstNicknameStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        statusPublisher?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.status = $0 }
            .store(in: &cancellables)
    }

    public var hasNickname: Bool { nickname != nil }

    /// What the header shows: custom name > original > Matrix ID.
    public var shownName: String {
        PsstNameResolver.personName(userID: userID, displayName: originalName, nicknames: store.map)
    }

    public var draftIsTooLong: Bool { PsstNicknameValidation.isTooLong(draft) }

    public func beginEditing() {
        draft = nickname ?? originalName ?? ""
        isEditing = true
    }

    public func commit() {
        let value = PsstNicknameValidation.normalized(draft)
        isEditing = false
        guard value != nickname else { return }
        // Typing exactly the original name back = no custom name.
        save(value == originalName ? nil : value)
        nickname = value == originalName ? nil : value
    }

    public func restoreOriginal() {
        guard nickname != nil else { return }
        save(nil)
        nickname = nil
    }

    public func updateOriginalName(_ name: String?) {
        if let name = Self.clean(name) { originalName = name }
    }

    private func reload() {
        nickname = store.nickname(for: userID)
        if originalName == nil { originalName = store.originalName(for: userID) }
    }

    private static func clean(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return name
    }

    var statusText: String? {
        switch status {
        case .idle, .synced: nil
        case .syncing: contactsTr("contacts_status_syncing")
        case .pending: contactsTr("contacts_status_pending")
        case .waitingForKeys: contactsTr("contacts_status_waiting_for_keys")
        case .failed: contactsTr("contacts_status_failed")
        }
    }
}

/// A Form section: custom name, original name, Matrix ID, Edit / Restore.
public struct PsstNicknameSection: View {
    @ObservedObject var model: PsstNicknameProfileModel

    public init(model: PsstNicknameProfileModel) {
        self.model = model
    }

    public var body: some View {
        Section {
            if let nickname = model.nickname {
                LabeledContent(contactsTr("contacts_custom_name"), value: nickname)
            }
            LabeledContent(contactsTr("contacts_original_name"), value: model.originalName ?? contactsTr("contacts_original_name_none"))
            LabeledContent(contactsTr("contacts_user_id")) {
                Text(model.userID)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button {
                model.beginEditing()
            } label: {
                Label(contactsTr("contacts_edit_name"), systemImage: "pencil")
            }
            if model.hasNickname {
                Button(role: .destructive) {
                    model.restoreOriginal()
                } label: {
                    Label(contactsTr("contacts_restore_name"), systemImage: "arrow.uturn.backward")
                }
            }
        } header: {
            Text(contactsTr("contacts_section_title"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(contactsTr("contacts_section_footer"))
                if let status = model.statusText {
                    Text(status)
                }
            }
        }
        .sheet(isPresented: $model.isEditing) {
            PsstNicknameEditorView(model: model)
        }
    }
}

public struct PsstNicknameEditorView: View {
    @ObservedObject var model: PsstNicknameProfileModel
    @FocusState private var focused: Bool

    public init(model: PsstNicknameProfileModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(contactsTr("contacts_editor_placeholder"), text: $model.draft)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { if !model.draftIsTooLong { model.commit() } }
                } header: {
                    Text(model.originalName ?? model.userID)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(contactsTr("contacts_editor_hint"))
                        if model.draftIsTooLong {
                            Text(contactsTr("contacts_too_long", PsstNicknameValidation.maxLength))
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle(contactsTr("contacts_edit_name"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(contactsTr("contacts_editor_cancel")) { model.isEditing = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(contactsTr("contacts_editor_save")) { model.commit() }
                        .disabled(model.draftIsTooLong)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }
}
