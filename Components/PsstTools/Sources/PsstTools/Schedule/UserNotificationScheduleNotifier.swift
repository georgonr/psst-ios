// PSST (L2-D): the local "scheduled message is waiting" notification (no message text in it).
import Foundation
#if canImport(UserNotifications)
import UserNotifications

public struct UserNotificationScheduleNotifier: ScheduleNotifying {
    public static let identifierPrefix = "psst-tools.scheduled."

    public init() {}

    public func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func schedule(id: UUID, at date: Date) {
        let content = UNMutableNotificationContent()
        content.title = tr("schedule_notification_title")
        content.body = tr("schedule_notification_body")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(5, date.timeIntervalSinceNow), repeats: false)
        let request = UNNotificationRequest(identifier: Self.identifierPrefix + id.uuidString, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    public func cancel(id: UUID) {
        let identifier = Self.identifierPrefix + id.uuidString
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
#endif
