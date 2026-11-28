// PSST (L2-A): "New channel" form.
import SwiftUI

public struct PsstChannelCreateView: View {
    @ObservedObject var model: PsstChannelCreateViewModel
    let onCancel: () -> Void

    public init(model: PsstChannelCreateViewModel, onCancel: @escaping () -> Void) {
        self.model = model
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(roomsTr("channel_create_name"), text: $model.name)
                    TextField(roomsTr("channel_create_topic"), text: $model.topic, axis: .vertical)
                        .lineLimit(1...4)
                } footer: {
                    Text(roomsTr("channel_create_intro"))
                }

                Section {
                    Picker(roomsTr("channel_create_access"), selection: $model.access) {
                        Text(roomsTr("channel_access_public")).tag(PsstChannelAccess.publicLink)
                        Text(roomsTr("channel_access_invite")).tag(PsstChannelAccess.inviteOnly)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text(roomsTr("channel_create_access"))
                } footer: {
                    Text(model.access == .publicLink ? roomsTr("channel_access_public_footer") : roomsTr("channel_access_invite_footer"))
                }

                if model.access == .publicLink {
                    Section {
                        HStack(spacing: 2) {
                            Text(verbatim: "#")
                                .foregroundStyle(.secondary)
                            TextField(roomsTr("channel_create_alias"),
                                      text: Binding(get: { model.aliasLocalPart }, set: { model.aliasEditedByUser($0) }))
                                .autocorrectionDisabled()
                                .psstNoAutocapitalization()
                            Text(verbatim: ":" + model.request.serverName)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(roomsTr("channel_create_alias_header"))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if model.validationErrors.contains(.invalidAlias) {
                                Text(roomsTr("channel_create_alias_invalid"))
                                    .foregroundStyle(.red)
                            }
                            Text(model.linkPreview)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section {
                    Label(roomsTr("channel_create_e2ee"), systemImage: "lock.fill")
                    Label(roomsTr("channel_create_discussion"), systemImage: "bubble.left.and.bubble.right")
                } footer: {
                    Text(roomsTr("channel_create_how_footer"))
                }
            }
            .navigationTitle(roomsTr("channel_create_title"))
            .psstInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(roomsTr("action_cancel"), action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isCreating {
                        ProgressView()
                    } else {
                        Button(roomsTr("channel_create_action")) {
                            Task { await model.create() }
                        }
                        .disabled(!model.canCreate)
                    }
                }
            }
            .alert(roomsTr("channel_create_title"),
                   isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
                   actions: { Button(roomsTr("action_ok")) { model.errorMessage = nil } },
                   message: { Text(model.errorMessage ?? "") })
        }
    }
}

extension View {
    @ViewBuilder
    func psstInlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder
    func psstNoAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }
}
