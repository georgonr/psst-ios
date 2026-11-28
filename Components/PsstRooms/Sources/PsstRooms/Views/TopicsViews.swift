// PSST (L2-A): topic tabs above the group timeline, the topic editor and the room details toggle.
import SwiftUI

/// The tabs: "All" (= the room timeline, selected), one card per topic, "+" for a new topic.
public struct PsstTopicsBar: View {
    @ObservedObject var model: PsstTopicsViewModel

    public init(model: PsstTopicsViewModel) {
        self.model = model
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                TopicTab(title: roomsTr("topics_all"), subtitle: nil, systemImage: "number", isSelected: true, isClosed: false)
                    .accessibilityAddTraits(.isSelected)

                ForEach(model.visibleTopics) { topic in
                    Button {
                        model.select(topic)
                    } label: {
                        TopicTab(title: topic.title,
                                 subtitle: topic.replyCount > 0 ? roomsTr("topics_replies", topic.replyCount) : roomsTr("topics_no_replies"),
                                 systemImage: topic.isClosed ? "lock.fill" : "bubble.left.and.text.bubble.right",
                                 isSelected: false,
                                 isClosed: topic.isClosed)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(for: topic) }
                }

                if model.closedCount > 0 {
                    Button {
                        model.showClosed.toggle()
                    } label: {
                        TopicTab(title: model.showClosed ? roomsTr("topics_hide_closed") : roomsTr("topics_show_closed", model.closedCount),
                                 subtitle: nil, systemImage: "lock", isSelected: false, isClosed: true)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    model.beginCreate()
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.accentColor.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(roomsTr("topics_new"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .sheet(item: $model.editor) { editor in
            PsstTopicEditorView(model: model, editor: editor)
        }
        .alert(roomsTr("topics_title"),
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
               actions: { Button(roomsTr("action_ok")) { model.errorMessage = nil } },
               message: { Text(model.errorMessage ?? "") })
    }

    @ViewBuilder
    private func menu(for topic: PsstTopic) -> some View {
        Button { model.select(topic) } label: { Label(roomsTr("topics_open"), systemImage: "arrow.right.circle") }
        if model.canRename(topic) {
            Button { model.beginRename(topic) } label: { Label(roomsTr("topics_rename"), systemImage: "pencil") }
        }
        if model.canToggleClosed(topic) {
            if topic.isClosed {
                Button { Task { await model.setClosed(false, topic: topic) } } label: { Label(roomsTr("topics_reopen"), systemImage: "lock.open") }
            } else {
                Button { Task { await model.setClosed(true, topic: topic) } } label: { Label(roomsTr("topics_close"), systemImage: "lock") }
            }
        }
    }

    private struct TopicTab: View {
        let title: String
        let subtitle: String?
        let systemImage: String
        let isSelected: Bool
        let isClosed: Bool

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.footnote)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .frame(maxWidth: 180)
            .foregroundStyle(isSelected ? Color.white : (isClosed ? Color.secondary : Color.primary))
            .background(RoundedRectangle(cornerRadius: 12).fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.12)))
        }
    }
}

/// New topic / rename.
public struct PsstTopicEditorView: View {
    @ObservedObject var model: PsstTopicsViewModel
    let editor: PsstTopicsViewModel.Editor
    @FocusState private var focused: Bool

    public init(model: PsstTopicsViewModel, editor: PsstTopicsViewModel.Editor) {
        self.model = model
        self.editor = editor
    }

    private var isCreate: Bool { editor == .create }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(roomsTr("topics_editor_placeholder"), text: $model.editorTitle)
                        .focused($focused)
                } footer: {
                    Text(isCreate ? roomsTr("topics_editor_create_footer") : roomsTr("topics_editor_rename_footer"))
                }
            }
            .navigationTitle(isCreate ? roomsTr("topics_new") : roomsTr("topics_rename"))
            .psstInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(roomsTr("action_cancel")) { model.editor = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isWorking {
                        ProgressView()
                    } else {
                        Button(isCreate ? roomsTr("topics_editor_create") : roomsTr("action_save")) {
                            Task { await model.saveEditor() }
                        }
                        .disabled(!model.canSaveEditor)
                    }
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }
}

/// Room details: turn topics on / off (admins), with an explanation for everybody else.
public struct PsstTopicsSettingsSection: View {
    @ObservedObject var model: PsstTopicsViewModel

    public init(model: PsstTopicsViewModel) {
        self.model = model
    }

    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isEnabled }, set: { value in Task { await model.setEnabled(value) } })) {
                Label(roomsTr("topics_settings_toggle"), systemImage: "rectangle.split.3x1")
            }
            .disabled(model.isWorking || !(model.backend?.canManageTopics ?? false))
        } header: {
            Text(roomsTr("topics_title"))
        } footer: {
            Text(roomsTr("topics_settings_footer"))
        }
    }
}

/// The small icon after the room name in the room list.
public struct PsstRoomKindIcon: View {
    @ObservedObject private var registry = PsstRoomsRegistry.shared
    let roomID: String?

    public init(roomID: String?) {
        self.roomID = roomID
    }

    public var body: some View {
        if let roomID, let kind = registry.kind(of: roomID) {
            Image(systemName: Self.systemImage(for: kind))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Self.label(for: kind))
        }
    }

    public static func systemImage(for kind: PsstRoomKind) -> String {
        switch kind {
        case .channel: "megaphone.fill"
        case .discussion: "bubble.left.and.bubble.right.fill"
        case .topics: "rectangle.split.3x1.fill"
        }
    }

    public static func label(for kind: PsstRoomKind) -> String {
        switch kind {
        case .channel: roomsTr("kind_channel")
        case .discussion: roomsTr("kind_discussion")
        case .topics: roomsTr("kind_topics")
        }
    }
}
