// PSST (LORA-CORE): the app's one LoRa session (one radio for the phone) and the local notification for LoRa messages
// received while the app is in the background (process alive only — no Bluetooth background mode).
import Foundation
import PsstCoreKit
#if canImport(UIKit)
import UIKit
import UserNotifications
#endif

@MainActor
public enum PsstCore {
    public static let session: PsstCoreSession = {
        let session = PsstCoreSession(transport: PsstCoreBLETransport())
        session.onIncomingMessage = { message, title in
            PsstCore.notify(message, title: title)
        }
        return session
    }()

    /// The `receiver_id` of the local notification (the account the room belongs to), set by the app.
    public static var receiverID: String?

    private static func notify(_ message: PsstCoreMessage, title: String) {
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message.text
        content.threadIdentifier = "psst-lora"
        var userInfo: [String: String] = [:]
        // The keys of NotificationConstants.UserInfoKey: a tap opens the room like a Matrix notification.
        if let roomID = message.conversation.roomID { userInfo["room_id"] = roomID }
        if let receiverID { userInfo["receiver_id"] = receiverID }
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: "psst-lora-" + message.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        #endif
    }
}
