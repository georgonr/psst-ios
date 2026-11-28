// PSST (L2-B): the no-forwarding toggle in room details.
import Combine
import Foundation

@MainActor
public final class PsstNoForwardSettingModel: ObservableObject {
    @Published public private(set) var isEnabled: Bool
    /// The user's power level allows sending `eu.macet.psst.no_forward` (admins by default).
    @Published public var canEdit: Bool
    @Published public private(set) var isSending = false
    @Published public var errorMessage: String?

    public let roomID: String
    /// Sends the state event; returns success.
    public var send: ((Bool) async -> Bool)?
    /// Objects kept alive with the model (the app's SDK state subscription).
    public var keepAlive: [AnyObject] = []

    private let store: PsstNoForwardStore
    private var observer: AnyCancellable?

    public init(roomID: String, canEdit: Bool, store: PsstNoForwardStore = .shared) {
        self.roomID = roomID
        self.canEdit = canEdit
        self.store = store
        isEnabled = store.isEnabled(roomID)
        observer = NotificationCenter.default.publisher(for: PsstNoForwardStore.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, (notification.object as? String) == roomID else { return }
                isEnabled = self.store.isEnabled(roomID)
            }
    }

    public var statusText: String {
        isEnabled ? PsstOrganizeL10n.tr("org_on") : PsstOrganizeL10n.tr("org_off")
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled, canEdit, !isSending, let send else { return }
        isSending = true
        isEnabled = enabled // optimistic; reverted on failure
        Task {
            defer { isSending = false }
            if await send(enabled) {
                store.apply(roomID: roomID, enabled: enabled, timestamp: 0)
            } else {
                isEnabled = store.isEnabled(roomID)
                errorMessage = PsstOrganizeL10n.tr("org_nf_failed")
            }
        }
    }
}
