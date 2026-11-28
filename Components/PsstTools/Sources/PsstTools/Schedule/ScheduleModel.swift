// PSST (L2-D): scheduled and repeating messages — model and scheduling math.
//
// Occurrence n of a schedule is always computed from the first date (the anchor), never from the previous
// occurrence: a monthly message on the 31st goes out on Feb 28/29, then again on Mar 31 (no drift), and a daily
// message at 09:00 stays at 09:00 local time across daylight saving changes.
import Foundation

public enum ScheduleRepeat: String, Codable, CaseIterable, Sendable, Identifiable {
    case never
    case daily
    case weekly
    case monthly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .never: tr("schedule_repeat_never")
        case .daily: tr("schedule_repeat_daily")
        case .weekly: tr("schedule_repeat_weekly")
        case .monthly: tr("schedule_repeat_monthly")
        }
    }
}

/// Where a scheduled message waits until it is sent.
public enum ScheduleMode: String, Codable, Sendable {
    /// Encrypted room: the text stays on this phone and psst lab sends it (end-to-end encrypted) when due.
    case device
    /// Unencrypted room: the server holds the message as an MSC4140 delayed event and sends it itself.
    case server

    public var title: String {
        switch self {
        case .device: tr("schedule_mode_device")
        case .server: tr("schedule_mode_server")
        }
    }

    public var explanation: String {
        switch self {
        case .device: tr("schedule_mode_device_explanation")
        case .server: tr("schedule_mode_server_explanation")
        }
    }
}

/// The encryption state of a room as far as the app knows it.
public enum RoomEncryption: Sendable {
    case encrypted
    case notEncrypted
    case unknown
}

public enum ScheduleModeResolver {
    /// The server is only used when the room is known to be unencrypted AND the server supports MSC4140.
    /// An unknown state counts as encrypted: the message content must never reach the server in an E2EE room.
    public static func mode(encryption: RoomEncryption, serverSupportsDelayedEvents: Bool) -> ScheduleMode {
        encryption == .notEncrypted && serverSupportsDelayedEvents ? .server : .device
    }
}

public enum ScheduleMath {
    /// Occurrence `index` (0 = the anchor itself) of the schedule, nil for index > 0 of a one-off message.
    public static func occurrence(_ index: Int, anchor: Date, repeat rule: ScheduleRepeat, calendar: Calendar) -> Date? {
        guard index >= 0 else { return nil }
        if index == 0 { return anchor }
        switch rule {
        case .never: return nil
        case .daily: return calendar.date(byAdding: .day, value: index, to: anchor)
        case .weekly: return calendar.date(byAdding: .day, value: 7 * index, to: anchor)
        case .monthly: return calendar.date(byAdding: .month, value: index, to: anchor) // clamps to the month's last day
        }
    }

    /// The first occurrence strictly after `date`, with its index (nil when a one-off message lies in the past).
    public static func next(after date: Date, anchor: Date, repeat rule: ScheduleRepeat, calendar: Calendar) -> (index: Int, date: Date)? {
        if anchor > date { return (0, anchor) }
        guard rule != .never else { return nil }
        let period: TimeInterval = switch rule {
        case .daily: 86_400
        case .weekly: 7 * 86_400
        case .monthly: 28 * 86_400
        case .never: 1
        }
        // Start a little before the estimate (DST and month lengths), then walk forward.
        var index = max(1, Int(date.timeIntervalSince(anchor) / period) - 2)
        while let candidate = occurrence(index, anchor: anchor, repeat: rule, calendar: calendar) {
            if candidate > date { return (index, candidate) }
            index += 1
        }
        return nil
    }

    /// Up to `limit` occurrences from index `fromIndex` on, not later than `notAfter`.
    public static func occurrences(fromIndex: Int, limit: Int, notAfter: Date, anchor: Date,
                                   repeat rule: ScheduleRepeat, calendar: Calendar) -> [(index: Int, date: Date)] {
        var result: [(Int, Date)] = []
        var index = fromIndex
        while result.count < limit, let date = occurrence(index, anchor: anchor, repeat: rule, calendar: calendar), date <= notAfter {
            result.append((index, date))
            index += 1
        }
        return result
    }
}

/// One MSC4140 delayed event the server holds for a scheduled message.
public struct ServerDelay: Codable, Equatable, Sendable {
    public var delayID: String
    public var index: Int
    public var date: Date

    public init(delayID: String, index: Int, date: Date) {
        self.delayID = delayID
        self.index = index
        self.date = date
    }
}

public enum ScheduleProblem: String, Codable, Sendable, Error {
    case sendFailed
    case serverRejected
    case delayTooLong

    public var message: String {
        switch self {
        case .sendFailed: tr("schedule_problem_send_failed")
        case .serverRejected: tr("schedule_problem_server_rejected")
        case .delayTooLong: tr("schedule_problem_delay_too_long")
        }
    }
}

public struct ScheduledMessage: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The Matrix user ID of the account that schedules (psst lab can hold several accounts).
    public var accountID: String
    public var roomID: String
    public var roomName: String
    public var body: String
    /// The first send date; repeats are computed from it.
    public var anchor: Date
    public var repeatRule: ScheduleRepeat
    public var mode: ScheduleMode
    /// Device mode: index of the next occurrence still to send.
    public var nextIndex: Int
    /// Server mode: delayed events waiting on the server.
    public var serverDelays: [ServerDelay]
    /// Server mode: the next occurrence index not yet handed to the server.
    public var nextServerIndex: Int
    public var createdAt: Date
    public var lastSentAt: Date?
    public var sentCount: Int
    public var problem: ScheduleProblem?

    public init(id: UUID = UUID(), accountID: String, roomID: String, roomName: String, body: String, anchor: Date,
                repeatRule: ScheduleRepeat, mode: ScheduleMode, createdAt: Date = Date()) {
        self.id = id
        self.accountID = accountID
        self.roomID = roomID
        self.roomName = roomName
        self.body = body
        self.anchor = anchor
        self.repeatRule = repeatRule
        self.mode = mode
        nextIndex = 0
        serverDelays = []
        nextServerIndex = 0
        self.createdAt = createdAt
        lastSentAt = nil
        sentCount = 0
        problem = nil
    }

    /// The date the message goes out next (nil when nothing is left).
    public func nextDate(calendar: Calendar) -> Date? {
        switch mode {
        case .device:
            ScheduleMath.occurrence(nextIndex, anchor: anchor, repeat: repeatRule, calendar: calendar)
        case .server:
            serverDelays.map(\.date).min()
        }
    }
}
