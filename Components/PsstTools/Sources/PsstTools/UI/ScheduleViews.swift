// PSST (L2-D): schedule sheet (send later / repeat) and the list of scheduled messages with edit and cancel.
import SwiftUI

/// Shows where a scheduled message waits (this phone / psst server).
public struct ScheduleModeBadge: View {
    let mode: ScheduleMode

    public init(mode: ScheduleMode) {
        self.mode = mode
    }

    public var body: some View {
        Label(mode.title, systemImage: mode == .device ? "iphone" : "server.rack")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(mode == .device ? Color.green.opacity(0.18) : Color.orange.opacity(0.2)))
            .accessibilityElement(children: .combine)
    }
}

public struct ScheduleMessageSheet: View {
    public typealias Save = @MainActor (_ body: String, _ date: Date, _ repeat: ScheduleRepeat) async -> ScheduleProblem?

    let roomName: String
    let mode: ScheduleMode
    let isEditing: Bool
    let onSave: Save
    let onCancel: () -> Void

    @State private var text: String
    @State private var date: Date
    @State private var repeatRule: ScheduleRepeat
    @State private var isSaving = false
    @State private var problem: ScheduleProblem?

    public init(roomName: String, mode: ScheduleMode, initialBody: String = "", initialDate: Date? = nil,
                initialRepeat: ScheduleRepeat = .never, isEditing: Bool = false,
                onSave: @escaping Save, onCancel: @escaping () -> Void) {
        self.roomName = roomName
        self.mode = mode
        self.isEditing = isEditing
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: initialBody)
        _date = State(initialValue: initialDate ?? Self.defaultDate())
        _repeatRule = State(initialValue: initialRepeat)
    }

    /// The next full hour, at least 10 minutes from now.
    nonisolated static func defaultDate(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let later = now.addingTimeInterval(10 * 60)
        let hour = calendar.dateInterval(of: .hour, for: later)?.end ?? later
        return hour
    }

    private var canSave: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(roomName).font(.headline).lineLimit(1)
                        Spacer()
                        ScheduleModeBadge(mode: mode)
                    }
                    Text(mode.explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section(tr("schedule_message")) {
                    TextField(tr("schedule_message_placeholder"), text: $text, axis: .vertical)
                        .lineLimit(3...8)
                }

                Section {
                    DatePicker(tr("schedule_when"), selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    Picker(tr("schedule_repeat"), selection: $repeatRule) {
                        ForEach(ScheduleRepeat.allCases) { rule in
                            Text(rule.title).tag(rule)
                        }
                    }
                } footer: {
                    Text(mode == .device ? tr("schedule_footer_device", psstToolsAppName) : tr("schedule_footer_server"))
                }

                if let problem {
                    Section {
                        Label(problem.message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(isEditing ? tr("schedule_edit_title") : tr("schedule_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("action_cancel"), action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(tr("schedule_save")) {
                            isSaving = true
                            Task {
                                problem = await onSave(text.trimmingCharacters(in: .whitespacesAndNewlines), date, repeatRule)
                                isSaving = false
                            }
                        }
                        .disabled(!canSave)
                    }
                }
            }
        }
    }
}

/// The scheduled messages of one room (roomID set) or of the whole account.
public struct ScheduledMessagesList: View {
    @ObservedObject var engine: ScheduledMessagesEngine
    let roomID: String?
    let onClose: (() -> Void)?

    @State private var editing: ScheduledMessage?
    @State private var confirmCancel: ScheduledMessage?

    public init(engine: ScheduledMessagesEngine, roomID: String? = nil, onClose: (() -> Void)? = nil) {
        self.engine = engine
        self.roomID = roomID
        self.onClose = onClose
    }

    private var items: [ScheduledMessage] {
        roomID.map { engine.messages(roomID: $0) } ?? engine.messages
    }

    public var body: some View {
        NavigationStack {
            List {
                if engine.isStoreUnavailable {
                    Label(tr("schedule_store_locked"), systemImage: "lock")
                        .foregroundStyle(.secondary)
                }
                if items.isEmpty {
                    Text(tr("schedule_list_empty"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { message in
                        row(message)
                    }
                }
                Section {
                    EmptyView()
                } footer: {
                    Text(tr("schedule_list_footer", psstToolsAppName))
                }
            }
            .navigationTitle(tr("schedule_list_title"))
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(tr("action_close"), action: onClose)
                    }
                }
            }
            .task { await engine.tick(forceServerSync: true) }
            .refreshable { await engine.tick(forceServerSync: true) }
            .sheet(item: $editing) { message in
                ScheduleMessageSheet(roomName: message.roomName, mode: message.mode, initialBody: message.body,
                                     initialDate: message.nextDate(calendar: engine.calendar) ?? message.anchor,
                                     initialRepeat: message.repeatRule, isEditing: true,
                                     onSave: { body, date, rule in
                                         switch await engine.update(id: message.id, body: body, date: date, repeat: rule) {
                                         case .success:
                                             editing = nil
                                             return nil
                                         case .failure(let problem):
                                             return problem
                                         }
                                     },
                                     onCancel: { editing = nil })
            }
            .confirmationDialog(tr("schedule_cancel_confirm"), isPresented: Binding(get: { confirmCancel != nil }, set: { if !$0 { confirmCancel = nil } }),
                                titleVisibility: .visible) {
                Button(tr("schedule_cancel_message"), role: .destructive) {
                    if let message = confirmCancel {
                        Task { await engine.cancel(id: message.id) }
                    }
                    confirmCancel = nil
                }
            }
        }
    }

    private func row(_ message: ScheduledMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if roomID == nil {
                    Text(message.roomName).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Spacer()
                ScheduleModeBadge(mode: message.mode)
            }
            Text(message.body).lineLimit(3)
            HStack(spacing: 6) {
                Image(systemName: message.repeatRule == .never ? "clock" : "repeat")
                if let next = message.nextDate(calendar: engine.calendar) {
                    Text(next.formatted(date: .abbreviated, time: .shortened))
                }
                if message.repeatRule != .never {
                    Text("· " + message.repeatRule.title)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if let problem = message.problem {
                Label(problem.message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { editing = message }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { confirmCancel = message } label: {
                Label(tr("schedule_cancel_message"), systemImage: "trash")
            }
            Button { Task { _ = await engine.sendImmediately(id: message.id) } } label: {
                Label(tr("schedule_send_now"), systemImage: "paperplane")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button { editing = message } label: { Label(tr("schedule_edit"), systemImage: "pencil") }
            Button { Task { _ = await engine.sendImmediately(id: message.id) } } label: { Label(tr("schedule_send_now"), systemImage: "paperplane") }
            Button(role: .destructive) { confirmCancel = message } label: { Label(tr("schedule_cancel_message"), systemImage: "trash") }
        }
    }
}
