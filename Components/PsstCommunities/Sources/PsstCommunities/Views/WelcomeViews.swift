// PSST (R-2701 B1): welcome message settings and the welcome card; forwarded-from line (B3).
import SwiftUI

public struct PsstWelcomeSettingsView: View {
    @ObservedObject var model: PsstWelcomeSettingsModel
    let onDone: () -> Void

    public init(model: PsstWelcomeSettingsModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(communitiesTr("welcome_toggle"), isOn: $model.isEnabled)
                }
                if model.isEnabled {
                    Section {
                        TextField(communitiesTr("welcome_placeholder"), text: $model.text, axis: .vertical)
                            .lineLimit(4...12)
                            .frame(maxWidth: .infinity, alignment: .leading) // PSST (R-2701-UX B4): full width, ≥ 4 lines
                    } footer: {
                        Text(communitiesTr("welcome_remaining", model.remaining))
                            .foregroundStyle(model.remaining < 0 ? Color.red : Color.secondary)
                    }
                }
                Section {
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(communitiesTr("welcome_footer"))
                        if model.isCommunity { Text(communitiesTr("welcome_footer_community")) }
                    }
                }
            }
            .navigationTitle(communitiesTr("welcome_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(communitiesTr("action_cancel"), action: onDone).disabled(model.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving {
                        ProgressView()
                    } else {
                        Button(communitiesTr("action_save")) { Task { await model.save() } }
                            .disabled(!model.canSave)
                    }
                }
            }
            .alert(communitiesTr("welcome_title"),
                   isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
                   actions: { Button(communitiesTr("action_ok")) { model.errorMessage = nil } },
                   message: { Text(model.errorMessage ?? "") })
        }
    }
}

/// The welcome card the new member sees at the top of the room.
public struct PsstWelcomeCard: View {
    let body_: String
    let onClose: () -> Void

    public init(body: String, onClose: @escaping () -> Void) {
        body_ = body
        self.onClose = onClose
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.wave")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(communitiesTr("welcome_card_title")).font(.subheadline.weight(.semibold))
                Text(body_)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(communitiesTr("welcome_card_close"))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.1)))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// "Preposlané z <kanál>" above a forwarded message; opens the original post.
public struct PsstForwardedFromLabel: View {
    let channelName: String?
    let onOpen: () -> Void

    public init(channelName: String?, onOpen: @escaping () -> Void) {
        self.channelName = channelName
        self.onOpen = onOpen
    }

    public var body: some View {
        let text = PsstForwarding.label(channelName: channelName)
        Button(action: onOpen) {
            Label(text, systemImage: "arrowshape.turn.up.right")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(communitiesTr("forwarded_open_a11y", text))
    }
}
