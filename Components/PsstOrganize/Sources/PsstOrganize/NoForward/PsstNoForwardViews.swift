// PSST (L2-B): the no-forwarding section of room details and the notice shown in the message menu.
import SwiftUI

/// A `Section` for the room details `Form`: a toggle for admins, the read-only value for everybody else, and the
/// truthful explanation of what it does — and doesn't — protect.
public struct PsstNoForwardSection: View {
    @ObservedObject var model: PsstNoForwardSettingModel

    public init(model: PsstNoForwardSettingModel) {
        self.model = model
    }

    public var body: some View {
        Section {
            if model.canEdit {
                Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) })) {
                    Label(PsstOrganizeL10n.tr("org_nf_title"), systemImage: "arrowshape.turn.up.right.circle")
                }
                .disabled(model.isSending)
            } else {
                LabeledContent {
                    Text(model.statusText)
                } label: {
                    Label(PsstOrganizeL10n.tr("org_nf_title"), systemImage: "arrowshape.turn.up.right.circle")
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(PsstOrganizeL10n.tr("org_nf_explanation"))
                if !model.canEdit {
                    Text(PsstOrganizeL10n.tr("org_nf_admins_only"))
                }
            }
        }
        .alert(PsstOrganizeL10n.tr("org_nf_title"),
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
               actions: { Button(PsstOrganizeL10n.tr("org_ok")) { model.errorMessage = nil } },
               message: { Text(model.errorMessage ?? "") })
    }
}

/// Shown at the bottom of the message menu in a room with no-forwarding on (the actions themselves are hidden).
public struct PsstNoForwardMenuNotice: View {
    public init() { }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.circle")
                .foregroundStyle(.secondary)
            Text(PsstOrganizeL10n.tr("org_nf_menu_notice"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
