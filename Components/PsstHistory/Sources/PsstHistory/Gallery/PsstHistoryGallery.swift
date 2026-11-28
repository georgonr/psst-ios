// PSST (L2-E): simulator gallery — every new screen with mock data, no network.
import SwiftUI

public enum PsstHistoryGallery {
    @MainActor
    public static var screens: [(id: String, title: String, view: AnyView)] {
        [
            ("history-dm-both", "Clear history (1:1, may delete both sides)",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .included)), onClose: {}))),
            ("history-dm-own-only", "Clear history (1:1, power level too low for the other side)",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .notPermitted(ownLevel: 0, requiredLevel: 50)),
                                                    choice: .everyone), onClose: {}))),
            ("history-group", "Clear history (group)",
             AnyView(ClearHistorySheet(model: model(otherName: nil, scope: .init(ownMessages: true, others: .notOneToOne)), onClose: {}))),
            ("history-progress", "Clear for everyone — progress",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .included),
                                                    phase: .working(.init(phase: .redacting, total: 240, done: 87))), onClose: {}))),
            ("history-rate-limit", "Clear for everyone — waiting for the server",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .included),
                                                    phase: .working(.init(phase: .waitingForServer(seconds: 12), total: 240, done: 120))), onClose: {}))),
            ("history-done", "Clear for everyone — done",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .included),
                                                    phase: .finishedEveryone(.init(phase: .finished, total: 240, done: 238, failed: 2))), onClose: {}))),
            ("history-offline", "Clear history — offline",
             AnyView(ClearHistorySheet(model: model(scope: .init(ownMessages: true, others: .included),
                                                    phase: .failed(historyTr("history_error_offline"))), onClose: {}))),
            ("history-swipe", "Room list swipe action", AnyView(SwipeDemo()))
        ]
    }

    @MainActor
    static func model(otherName: String? = "Mama", scope: RedactionScope, choice: ClearHistoryModel.Choice = .onlyMe,
                      phase: ClearHistoryModel.Phase = .choosing) -> ClearHistoryModel {
        let model = ClearHistoryModel(roomID: "!mock:psst.pro", roomName: otherName ?? "Rodina", otherName: otherName, scope: scope,
                                      actions: ClearHistoryActions(clearForMe: {},
                                                                   clearForEveryone: { _ in HistoryRedactionProgress(phase: .finished) }),
                                      phase: phase)
        model.choice = choice
        return model
    }
}

/// A mock room list with the swipe action revealed on the first row by default.
private struct SwipeDemo: View {
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(["Mama", "Rodina", "Peter"], id: \.self) { name in
                    HStack {
                        Circle().fill(Color.gray.opacity(0.3)).frame(width: 44, height: 44)
                        VStack(alignment: .leading) {
                            Text(verbatim: name).font(.headline)
                            Text(verbatim: "…").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.white)
                    .modifier(ClearHistorySwipeModifier(action: {}, initiallyOpen: name == "Mama"))
                    Divider()
                }
            }
        }
    }
}
