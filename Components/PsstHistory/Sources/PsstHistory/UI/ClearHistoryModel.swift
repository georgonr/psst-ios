// PSST (L2-E): view model of the "Clear history" sheet.
import Combine
import Foundation

public struct ClearHistoryActions: Sendable {
    public var clearForMe: @Sendable () async throws -> Void
    public var clearForEveryone: @Sendable (_ progress: @escaping @Sendable (HistoryRedactionProgress) -> Void) async throws -> HistoryRedactionProgress

    public init(clearForMe: @escaping @Sendable () async throws -> Void,
                clearForEveryone: @escaping @Sendable (_ progress: @escaping @Sendable (HistoryRedactionProgress) -> Void) async throws -> HistoryRedactionProgress) {
        self.clearForMe = clearForMe
        self.clearForEveryone = clearForEveryone
    }
}

@MainActor
public final class ClearHistoryModel: ObservableObject {
    public enum Choice: Equatable, Sendable {
        case onlyMe
        case everyone
    }

    public enum Phase: Equatable, Sendable {
        case choosing
        case working(HistoryRedactionProgress?)
        case finishedOnlyMe
        case finishedEveryone(HistoryRedactionProgress)
        case failed(String)
    }

    public let roomID: String
    public let roomName: String
    /// The other person in a 1:1 chat.
    public let otherName: String?
    public let scope: RedactionScope
    @Published public var choice: Choice = .onlyMe
    @Published public var isConfirmingEveryone = false
    @Published public private(set) var phase: Phase

    private let actions: ClearHistoryActions
    private var task: Task<Void, Never>?

    public init(roomID: String, roomName: String, otherName: String?, scope: RedactionScope, actions: ClearHistoryActions, phase: Phase = .choosing) {
        self.roomID = roomID
        self.roomName = roomName
        self.otherName = otherName
        self.scope = scope
        self.actions = actions
        self.phase = phase
    }

    public var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    /// "For everyone" is offered only when at least the own messages may be redacted.
    public var canClearForEveryone: Bool { scope.ownMessages }

    // MARK: Texts

    public var title: String {
        if let otherName { return historyTr("history_title_dm", otherName) }
        return historyTr("history_title_room", roomName)
    }

    public var everyoneDescription: String {
        guard scope.ownMessages else { return historyTr("history_everyone_not_allowed") }
        switch scope.others {
        case .included:
            return historyTr("history_everyone_both", otherName ?? roomName)
        case .notPermitted(let ownLevel, let requiredLevel):
            return historyTr("history_everyone_only_mine_dm", otherName ?? roomName, ownLevel, requiredLevel)
        case .notOneToOne:
            return historyTr("history_everyone_only_mine_group")
        }
    }

    public var confirmEveryoneMessage: String {
        scope.includesOthers ? historyTr("history_confirm_everyone_both", otherName ?? roomName) : historyTr("history_confirm_everyone_mine")
    }

    public var progressText: String {
        guard case .working(let progress) = phase, let progress else { return historyTr("history_working") }
        switch progress.phase {
        case .scanning(let seen): return historyTr("history_progress_scanning", seen)
        case .redacting: return historyTr("history_progress_redacting", progress.done + progress.failed, progress.total)
        case .waitingForServer(let seconds): return historyTr("history_progress_waiting", seconds)
        case .finished: return historyTr("history_done_title")
        }
    }

    public var resultText: String {
        switch phase {
        case .finishedOnlyMe:
            return historyTr("history_done_only_me")
        case .finishedEveryone(let progress):
            var text = historyTr("history_done_everyone", progress.done)
            if progress.failed > 0 { text += "\n" + historyTr("history_done_failed", progress.failed) }
            return text
        default:
            return ""
        }
    }

    // MARK: Actions

    /// "Clear" tapped: only-for-me runs at once, for-everyone asks once more (it can't be undone).
    public func confirm() {
        guard !isWorking else { return }
        switch choice {
        case .onlyMe: start(.onlyMe)
        case .everyone: isConfirmingEveryone = true
        }
    }

    public func confirmEveryone() {
        isConfirmingEveryone = false
        start(.everyone)
    }

    /// Runs detached from the sheet: closing it doesn't stop the clear (the router keeps the model while it runs).
    private func start(_ choice: Choice) {
        phase = .working(nil)
        let actions = actions
        task = Task { [weak self] in
            do {
                switch choice {
                case .onlyMe:
                    try await actions.clearForMe()
                    self?.phase = .finishedOnlyMe
                case .everyone:
                    let result = try await actions.clearForEveryone { [weak self] progress in
                        Task { @MainActor in
                            guard let self, case .working = self.phase else { return }
                            self.phase = .working(progress)
                        }
                    }
                    self?.phase = .finishedEveryone(result)
                }
            } catch HistoryClearError.offline {
                self?.phase = .failed(historyTr("history_error_offline"))
            } catch HistoryClearError.server(let code) {
                self?.phase = .failed(historyTr("history_error_server", code))
            } catch {
                self?.phase = .failed(historyTr("history_error_server", String(describing: error)))
            }
        }
    }
}
