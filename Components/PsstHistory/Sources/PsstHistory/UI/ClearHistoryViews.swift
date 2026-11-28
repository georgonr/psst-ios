// PSST (L2-E): the "Clear history" sheet, the room list swipe action and the texts shown elsewhere in the app.
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct ClearHistorySheet: View {
    @ObservedObject var model: ClearHistoryModel
    let onClose: () -> Void

    public init(model: ClearHistoryModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack {
            Form {
                switch model.phase {
                case .choosing:
                    choosing
                case .working:
                    working
                case .finishedOnlyMe, .finishedEveryone:
                    Section {
                        Label(historyTr("history_done_title"), systemImage: "checkmark.circle")
                            .font(.headline)
                        Text(model.resultText)
                    } footer: {
                        Text(historyTr("history_done_footer"))
                    }
                case .failed(let message):
                    Section {
                        Label(historyTr("history_error_title"), systemImage: "exclamationmark.triangle")
                            .font(.headline)
                        Text(message)
                    }
                }
            }
            .navigationTitle(historyTr("history_action"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.isWorking ? historyTr("history_hide") : historyTr("history_close"), action: onClose)
                }
            }
            .alert(historyTr("history_confirm_everyone_title"), isPresented: $model.isConfirmingEveryone) {
                Button(historyTr("history_cancel"), role: .cancel) { }
                Button(historyTr("history_confirm_everyone_action"), role: .destructive) { model.confirmEveryone() }
            } message: {
                Text(model.confirmEveryoneMessage)
            }
        }
    }

    @ViewBuilder
    private var choosing: some View {
        Section {
            Text(model.title)
                .font(.headline)
            Text(historyTr("history_keeps"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        Section {
            option(.onlyMe, title: historyTr("history_only_me"), detail: historyTr("history_only_me_detail"), enabled: true)
            option(.everyone, title: historyTr("history_everyone"), detail: model.everyoneDescription, enabled: model.canClearForEveryone)
        } footer: {
            Text(historyTr("history_local_footer"))
        }

        Section {
            Button(role: .destructive, action: model.confirm) {
                Text(historyTr("history_confirm_action"))
                    .frame(maxWidth: .infinity)
            }
        } footer: {
            Text(historyTr("history_leave_hint"))
        }
    }

    private func option(_ choice: ClearHistoryModel.Choice, title: String, detail: String, enabled: Bool) -> some View {
        Button {
            model.choice = choice
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.choice == choice ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.choice == choice ? Color.accentColor : Color.secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(model.choice == choice ? .isSelected : [])
    }

    @ViewBuilder
    private var working: some View {
        Section {
            if case .working(let progress) = model.phase, let progress, progress.total > 0 {
                ProgressView(value: progress.fraction)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
            Text(model.progressText)
        } footer: {
            Text(historyTr("history_working_footer"))
        }
    }
}

// MARK: - Room list swipe

/// Swipe a room cell to the left to reveal "Clear history" (the room list is a LazyVStack, not a List, so the
/// system `.swipeActions` are not available). Only clearly horizontal drags count, so scrolling is not disturbed.
public struct ClearHistorySwipeModifier: ViewModifier {
    let action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var isOpen = false
    private let revealWidth: CGFloat = 96

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    /// Gallery: shown already revealed.
    init(action: @escaping () -> Void, initiallyOpen: Bool) {
        self.action = action
        _isOpen = State(initialValue: initiallyOpen)
        _offset = State(initialValue: initiallyOpen ? -96 : 0)
    }

    public func body(content: Content) -> some View {
        ZStack(alignment: .trailing) {
            if offset < 0 {
                Button {
                    close()
                    action()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "eraser")
                        Text(historyTr("history_swipe_action"))
                            .font(.caption2)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.white)
                    .frame(width: revealWidth)
                    .frame(maxHeight: .infinity)
                    .background(Color.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(historyTr("history_action"))
            }
            content
                .offset(x: offset)
                .allowsHitTesting(!isOpen)
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if isOpen { close() } })
        #if os(iOS)
        // A UIKit pan that only begins for clearly horizontal movement: a SwiftUI DragGesture inside the room list's
        // ScrollView would compete with (and on iOS 18 block) vertical scrolling.
        .gesture(HorizontalPanGesture(onChanged: changed, onEnded: ended))
        #else
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                    changed(value.translation.width)
                }
                .onEnded { value in ended(value.translation.width) }
        )
        #endif
        .accessibilityAction(named: Text(historyTr("history_action")), action)
    }

    private func changed(_ dx: CGFloat) {
        let base: CGFloat = isOpen ? -revealWidth : 0
        offset = min(0, max(-revealWidth * 1.3, base + dx))
    }

    private func ended(_ dx: CGFloat) {
        let shouldOpen = (isOpen ? -revealWidth : 0) + dx < -revealWidth / 2
        withAnimation(.snappy) {
            isOpen = shouldOpen
            offset = shouldOpen ? -revealWidth : 0
        }
    }

    private func close() {
        withAnimation(.snappy) {
            isOpen = false
            offset = 0
        }
    }
}

#if os(iOS)
/// Horizontal pan for the swipe action; vertical pans fail at once and leave the scroll view alone.
struct HorizontalPanGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .changed: onChanged(dx)
        case .ended: onEnded(dx)
        case .cancelled, .failed: onEnded(0)
        default: break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 2
        }
    }
}
#endif

public extension View {
    /// PSST (L2-E): the room list swipe action "Clear history".
    func psstClearHistorySwipe(action: @escaping () -> Void) -> some View {
        modifier(ClearHistorySwipeModifier(action: action))
    }
}

// MARK: - Texts used by the app

public enum PsstHistoryTexts {
    /// Room list context menu, room details row.
    public static var action: String { historyTr("history_action") }
    public static var roomDetailsFooter: String { historyTr("history_room_details_footer") }
    /// Room list preview of a cleared chat whose newest event lies before the cutoff.
    public static var clearedPreview: String { historyTr("history_preview_cleared") }
    /// Added to the leave confirmation: after leaving, a new invite is needed.
    public static var leaveWarning: String { historyTr("history_leave_warning") }
}
