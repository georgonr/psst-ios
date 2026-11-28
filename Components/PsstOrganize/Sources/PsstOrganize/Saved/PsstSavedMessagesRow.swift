// PSST (L2-B): the "Saved" row pinned at the top of the room list (above the regular, SDK-ordered rooms).
import SwiftUI

public struct PsstSavedMessagesRow: View {
    @ObservedObject var model: PsstSavedMessagesModel

    public init(model: PsstSavedMessagesModel) {
        self.model = model
    }

    public var body: some View {
        Button { model.open() } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.accentColor)
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 52, height: 52)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(model.row.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(PsstOrganizeL10n.tr("org_saved_pinned"))
                        Spacer(minLength: 8)
                        if let time = model.row.timeText() {
                            Text(time)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Text(model.row.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        if model.isWorking {
                            ProgressView()
                        } else if model.row.unreadCount > 0 {
                            Circle().fill(Color.accentColor).frame(width: 12, height: 12)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isWorking)
        .alert(PsstOrganizeL10n.tr("org_saved_title"),
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
               actions: { Button(PsstOrganizeL10n.tr("org_ok")) { model.errorMessage = nil } },
               message: { Text(model.errorMessage ?? "") })
    }
}
