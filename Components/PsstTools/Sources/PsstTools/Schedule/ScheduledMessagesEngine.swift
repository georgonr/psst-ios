// PSST (L2-D): sends scheduled messages and keeps the server side (MSC4140) in sync.
//
// Device mode (encrypted rooms): when a message is due and psst lab runs (foreground timer, or the existing
// background app refresh which iOS runs when it decides to), the text goes out through the normal send path — end-to-
// end encrypted like any message. A local notification is planned for every due date ("a scheduled message is
// waiting — open psst lab"); it is withdrawn as soon as the message was sent, so it only shows when sending did not
// happen in time. The notification never contains the message text.
//
// Server mode (unencrypted rooms): each occurrence becomes one delayed event on the server; repeating messages keep
// `DelayedEventsAPI.repeatsAhead` future occurrences scheduled and are topped up whenever the app runs.
import Combine
import Foundation

public protocol ScheduleNotifying: Sendable {
    func requestAuthorization()
    /// Plans the "scheduled message is waiting" notification for `date` (replaces an earlier one for `id`).
    func schedule(id: UUID, at date: Date)
    func cancel(id: UUID)
}

public struct NoScheduleNotifier: ScheduleNotifying {
    public init() {}
    public func requestAuthorization() {}
    public func schedule(id: UUID, at date: Date) {}
    public func cancel(id: UUID) {}
}

@MainActor
public final class ScheduledMessagesEngine: ObservableObject {
    /// Sends `body` into the room now through the normal (end-to-end encrypted) path. Returns success.
    public typealias SendNow = @MainActor (_ roomID: String, _ body: String) async -> Bool

    /// The notification shows this long after the due date if the message still wasn't sent.
    public static let notificationGrace: TimeInterval = 120
    public static let foregroundInterval: TimeInterval = 20
    public static let serverSyncInterval: TimeInterval = 300

    @Published public private(set) var messages: [ScheduledMessage] = []
    @Published public private(set) var isBusy = false

    public let accountID: String
    public let calendar: Calendar
    private let store: ScheduledMessageStore
    private let notifier: ScheduleNotifying
    private let delayedEvents: DelayedEventsClient?
    private let sendNow: SendNow
    private let now: () -> Date

    private var isTicking = false
    private var lastServerSync: Date?
    private var timer: AnyCancellable?
    private var serverSupport: Bool?

    public init(accountID: String,
                store: ScheduledMessageStore,
                notifier: ScheduleNotifying = NoScheduleNotifier(),
                delayedEvents: DelayedEventsClient?,
                calendar: Calendar = .current,
                now: @escaping () -> Date = Date.init,
                sendNow: @escaping SendNow) {
        self.accountID = accountID
        self.store = store
        self.notifier = notifier
        self.delayedEvents = delayedEvents
        self.calendar = calendar
        self.now = now
        self.sendNow = sendNow
        refreshList()
    }

    // MARK: - Reading

    public func refreshList() {
        store.reload()
        messages = store.all(accountID: accountID).sorted {
            ($0.nextDate(calendar: calendar) ?? .distantFuture) < ($1.nextDate(calendar: calendar) ?? .distantFuture)
        }
    }

    public func messages(roomID: String) -> [ScheduledMessage] {
        messages.filter { $0.roomID == roomID }
    }

    public var isStoreUnavailable: Bool { store.isUnavailable }

    /// Whether the server supports MSC4140 (cached after the first successful check).
    public func serverSupportsDelayedEvents() async -> Bool {
        if let serverSupport { return serverSupport }
        guard let delayedEvents else { return false }
        let supported = await delayedEvents.isSupported()
        serverSupport = supported
        return supported
    }

    // MARK: - Scheduling

    public func schedule(roomID: String, roomName: String, body: String, date: Date,
                         repeat rule: ScheduleRepeat, mode: ScheduleMode) async -> Result<ScheduledMessage, ScheduleProblem> {
        let message = ScheduledMessage(accountID: accountID, roomID: roomID, roomName: roomName, body: body,
                                       anchor: date, repeatRule: rule, mode: mode, createdAt: now())
        return await activate(message)
    }

    /// Changes text, date and repeat. Server mode: the waiting delayed events are cancelled and created again
    /// (a delayed event can't be edited).
    public func update(id: UUID, body: String, date: Date, repeat rule: ScheduleRepeat) async -> Result<ScheduledMessage, ScheduleProblem> {
        guard var message = store.message(id: id) else { return .failure(.sendFailed) }
        if message.mode == .server {
            await cancelServerDelays(of: message)
        }
        message.body = body
        message.anchor = date
        message.repeatRule = rule
        message.nextIndex = 0
        message.serverDelays = []
        message.nextServerIndex = 0
        message.problem = nil
        return await activate(message)
    }

    public func cancel(id: UUID) async {
        guard let message = store.message(id: id) else { return }
        if message.mode == .server {
            await cancelServerDelays(of: message)
        }
        notifier.cancel(id: id)
        store.remove(id: id)
        refreshList()
    }

    /// "Send now": device mode sends the next occurrence immediately; server mode asks the server to send the next
    /// waiting delayed event now.
    public func sendImmediately(id: UUID) async -> Bool {
        guard let message = store.message(id: id) else { return false }
        switch message.mode {
        case .device:
            let sent = await sendDevice(message, at: now())
            refreshList()
            return sent
        case .server:
            guard let delayedEvents, let first = message.serverDelays.min(by: { $0.date < $1.date }) else { return false }
            guard case .success = await delayedEvents.update(delayID: first.delayID, action: .send) else { return false }
            var updated = message
            updated.serverDelays.removeAll { $0.delayID == first.delayID }
            updated.sentCount += 1
            updated.lastSentAt = now()
            await finishServer(updated)
            refreshList()
            return true
        }
    }

    // MARK: - Running

    public func startForegroundTimer() {
        guard timer == nil else { return }
        timer = Timer.publish(every: Self.foregroundInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { await self?.tick() }
            }
        Task { await tick() }
    }

    public func stopForegroundTimer() {
        timer = nil
    }

    /// Sends what is due (device mode) and, at most every few minutes or when forced, syncs the server side.
    public func tick(forceServerSync: Bool = false) async {
        guard !isTicking else { return }
        isTicking = true
        defer { isTicking = false }
        store.reload()
        let current = now()
        for message in store.due(at: current, calendar: calendar) where message.accountID == accountID {
            _ = await sendDevice(message, at: current)
        }
        if forceServerSync || lastServerSync.map({ current.timeIntervalSince($0) >= Self.serverSyncInterval }) ?? true {
            await syncServer()
        }
        refreshList()
    }

    /// Reconciles server-mode messages with the server's list of delayed events and tops up repeats.
    public func syncServer() async {
        let serverMessages = store.all(accountID: accountID).filter { $0.mode == .server }
        guard let delayedEvents, !serverMessages.isEmpty else { return }
        guard case .success(let list) = await delayedEvents.list() else { return }
        lastServerSync = now()
        let waiting = Set(list.map(\.delayID))
        let current = now()
        for var message in serverMessages {
            let gone = message.serverDelays.filter { !waiting.contains($0.delayID) }
            message.serverDelays.removeAll { !waiting.contains($0.delayID) }
            // A delayed event that disappeared after its date was sent by the server; earlier = cancelled elsewhere.
            for delay in gone where delay.date <= current.addingTimeInterval(60) {
                message.sentCount += 1
                message.lastSentAt = max(message.lastSentAt ?? .distantPast, delay.date)
            }
            await finishServer(message)
        }
        refreshList()
    }

    // MARK: - Private

    private func activate(_ message: ScheduledMessage) async -> Result<ScheduledMessage, ScheduleProblem> {
        var message = message
        switch message.mode {
        case .device:
            // A date in the past (e.g. edited late) goes out with the next tick of the foreground timer.
            notifier.requestAuthorization()
            guard store.upsert(message) else { return .failure(.sendFailed) }
            if let date = message.nextDate(calendar: calendar) {
                notifier.schedule(id: message.id, at: date.addingTimeInterval(Self.notificationGrace))
            }
            refreshList()
            return .success(message)
        case .server:
            let result = await topUp(&message)
            if let problem = result, message.serverDelays.isEmpty {
                return .failure(problem)
            }
            message.problem = result
            store.upsert(message)
            refreshList()
            return .success(message)
        }
    }

    /// Creates delayed events until the message has enough waiting occurrences. Returns a problem if one failed.
    private func topUp(_ message: inout ScheduledMessage) async -> ScheduleProblem? {
        guard let delayedEvents else { return .serverRejected }
        let current = now()
        let wanted = (message.repeatRule == .never ? 1 : DelayedEventsAPI.repeatsAhead) - message.serverDelays.count
        guard wanted > 0 else { return nil }
        let limit = current.addingTimeInterval(DelayedEventsAPI.maximumDelay)
        // Skip occurrences that are already (almost) due — the server needs a positive delay.
        var fromIndex = message.nextServerIndex
        while let date = ScheduleMath.occurrence(fromIndex, anchor: message.anchor, repeat: message.repeatRule, calendar: calendar),
              date <= current.addingTimeInterval(5) {
            if message.repeatRule == .never { break }
            fromIndex += 1
        }
        let occurrences = ScheduleMath.occurrences(fromIndex: fromIndex, limit: wanted, notAfter: limit,
                                                   anchor: message.anchor, repeat: message.repeatRule, calendar: calendar)
        for occurrence in occurrences {
            let delay = max(1, occurrence.date.timeIntervalSince(current))
            switch await delayedEvents.send(roomID: message.roomID, body: message.body, delay: delay) {
            case .success(let delayID):
                message.serverDelays.append(ServerDelay(delayID: delayID, index: occurrence.index, date: occurrence.date))
                message.nextServerIndex = occurrence.index + 1
            case .failure(let error):
                if case .server(let body) = error, body.errcode?.contains("MAX_DELAY") == true { return .delayTooLong }
                return .serverRejected
            }
        }
        if occurrences.isEmpty, message.serverDelays.isEmpty, message.nextServerIndex == 0 {
            return .delayTooLong // the first date lies beyond the longest delay the server accepts
        }
        return nil
    }

    private func finishServer(_ message: ScheduledMessage) async {
        var message = message
        if message.repeatRule != .never {
            message.problem = await topUp(&message)
        }
        if message.serverDelays.isEmpty, message.problem == nil {
            store.remove(id: message.id) // all occurrences went out
        } else {
            store.upsert(message)
        }
    }

    private func cancelServerDelays(of message: ScheduledMessage) async {
        guard let delayedEvents else { return }
        for delay in message.serverDelays {
            _ = await delayedEvents.update(delayID: delay.delayID, action: .cancel)
        }
    }

    @discardableResult
    private func sendDevice(_ message: ScheduledMessage, at date: Date) async -> Bool {
        var message = message
        guard await sendNow(message.roomID, message.body) else {
            message.problem = .sendFailed
            store.upsert(message)
            return false
        }
        message.sentCount += 1
        message.lastSentAt = date
        message.problem = nil
        // Missed occurrences (app not running) are not sent in a burst: continue with the next future one
        // ("send now" before the due date simply consumes the next occurrence).
        let following = ScheduleMath.next(after: date, anchor: message.anchor, repeat: message.repeatRule, calendar: calendar)?.index ?? 0
        let nextIndex = max(message.nextIndex + 1, following)
        if let nextDate = ScheduleMath.occurrence(nextIndex, anchor: message.anchor, repeat: message.repeatRule, calendar: calendar) {
            message.nextIndex = nextIndex
            store.upsert(message)
            notifier.schedule(id: message.id, at: nextDate.addingTimeInterval(Self.notificationGrace))
        } else {
            notifier.cancel(id: message.id)
            store.remove(id: message.id)
        }
        return true
    }
}
