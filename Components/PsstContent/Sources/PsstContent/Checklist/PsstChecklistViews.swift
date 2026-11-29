// PSST (L2c): checklist bubble (timeline) and checklist composer (attachment menu), modelled on Element X's
// PollView / PollFormScreen.
import SwiftUI

// MARK: - Bubble

public struct PsstChecklistBubble: View {
    let state: PsstChecklistState
    let ownUserID: String
    let displayName: (String) -> String
    /// Toggles the own reaction with this key on the checklist event (tick / untick / add item).
    let onToggleReaction: (String) -> Void

    @State private var isAdding = false
    @State private var newItemText = ""

    public init(state: PsstChecklistState, ownUserID: String,
                displayName: @escaping (String) -> String,
                onToggleReaction: @escaping (String) -> Void) {
        self.state = state
        self.ownUserID = ownUserID
        self.displayName = displayName
        self.onToggleReaction = onToggleReaction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checklist")
                    .foregroundStyle(.secondary)
                Text(state.checklist.title.isEmpty ? psstContentTr("psst_checklist_untitled") : state.checklist.title)
                    .font(.headline)
                Spacer(minLength: 8)
                Text(psstContentTr("psst_checklist_progress", state.doneCount, state.items.count))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ForEach(state.items) { item in
                row(item)
            }

            if state.canAdd(userID: ownUserID), state.items.count < PsstChecklist.maxItems {
                Button {
                    newItemText = ""
                    isAdding = true
                } label: {
                    Label(psstContentTr("psst_checklist_add_item"), systemImage: "plus")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: 320, alignment: .leading)
        .alert(psstContentTr("psst_checklist_add_item"), isPresented: $isAdding) {
            TextField(psstContentTr("psst_checklist_item_placeholder"), text: $newItemText)
            Button(psstContentTr("psst_common_cancel"), role: .cancel) { }
            Button(psstContentTr("psst_checklist_add")) {
                if let key = state.addReactionKey(text: newItemText, userID: ownUserID) {
                    onToggleReaction(key)
                }
            }
        }
    }

    private func row(_ item: PsstChecklistState.ItemState) -> some View {
        Button {
            onToggleReaction(item.tickKey)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isDone ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                        .strikethrough(item.isDone)
                        .foregroundStyle(item.isDone ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                    if let detail = detail(for: item) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.text)
        .accessibilityValue(item.isDone ? psstContentTr("psst_checklist_a11y_done") : psstContentTr("psst_checklist_a11y_open"))
    }

    private func detail(for item: PsstChecklistState.ItemState) -> String? {
        var parts: [String] = []
        if !item.ticks.isEmpty {
            let names = item.ticks.map { displayName($0.userID) }.joined(separator: ", ")
            let last = item.ticks.map(\.date).max() ?? Date()
            parts.append(psstContentTr("psst_checklist_ticked_by", names, PsstContentFormat.shortDateTime(last)))
        }
        if let addedBy = item.addedBy {
            parts.append(psstContentTr("psst_checklist_added_by", displayName(addedBy)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum PsstContentFormat {
    static func shortDateTime(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// m:ss
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// m:ss.t
    static func preciseDuration(_ seconds: TimeInterval) -> String {
        let tenths = max(0, Int((seconds * 10).rounded()))
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

// MARK: - Composer

@MainActor
public final class PsstChecklistComposerModel: ObservableObject {
    public struct Draft: Identifiable, Hashable {
        public let id = UUID()
        public var text: String
    }

    @Published public var title: String
    @Published public var items: [Draft]
    @Published public var allowOthersToAdd: Bool

    public init(title: String = "", items: [String] = ["", ""], allowOthersToAdd: Bool = true) {
        self.title = title
        self.items = items.map { Draft(text: $0) }
        self.allowOthersToAdd = allowOthersToAdd
    }

    public var checklist: PsstChecklist? {
        PsstChecklist.make(title: title, itemTexts: items.map(\.text), allowOthersToAdd: allowOthersToAdd)
    }

    public var canCreate: Bool { checklist != nil }
    public var canAddItem: Bool { items.count < PsstChecklist.maxItems }

    public func addItem() {
        guard canAddItem else { return }
        items.append(Draft(text: ""))
    }

    public func remove(_ draft: Draft) {
        items.removeAll { $0.id == draft.id }
    }
}

public struct PsstChecklistComposerScreen: View {
    @ObservedObject var model: PsstChecklistComposerModel
    let onCancel: () -> Void
    let onCreate: (PsstChecklist) -> Void

    public init(model: PsstChecklistComposerModel, onCancel: @escaping () -> Void, onCreate: @escaping (PsstChecklist) -> Void) {
        self.model = model
        self.onCancel = onCancel
        self.onCreate = onCreate
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(psstContentTr("psst_checklist_title_placeholder"), text: $model.title)
                } header: {
                    Text(psstContentTr("psst_checklist_title_header"))
                }

                Section {
                    ForEach($model.items) { $draft in
                        HStack {
                            Image(systemName: "circle").foregroundStyle(.secondary)
                            TextField(psstContentTr("psst_checklist_item_placeholder"), text: $draft.text)
                            if model.items.count > 1 {
                                Button {
                                    model.remove(draft)
                                } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(psstContentTr("psst_checklist_remove_item"))
                            }
                        }
                    }
                    if model.canAddItem {
                        Button {
                            model.addItem()
                        } label: {
                            Label(psstContentTr("psst_checklist_add_item"), systemImage: "plus")
                        }
                    }
                } header: {
                    Text(psstContentTr("psst_checklist_items_header"))
                }

                Section {
                    Toggle(psstContentTr("psst_checklist_allow_others"), isOn: $model.allowOthersToAdd)
                } footer: {
                    Text(model.allowOthersToAdd ? psstContentTr("psst_checklist_allow_others_footer_on")
                                                : psstContentTr("psst_checklist_allow_others_footer_off"))
                }
            }
            .navigationTitle(psstContentTr("psst_checklist_new"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(psstContentTr("psst_common_cancel"), action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(psstContentTr("psst_checklist_create")) {
                        if let checklist = model.checklist { onCreate(checklist) }
                    }
                    .disabled(!model.canCreate)
                }
            }
        }
    }
}
