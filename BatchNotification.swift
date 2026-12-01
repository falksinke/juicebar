import Foundation
import UserNotifications

/// Accessed only from the user's Notify action and its explicitly armed completion.
enum BatchNotification {
    static func authorize() async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined: return try await center.requestAuthorization(options: [.alert, .sound])
        default: return false
        }
    }

    static func deliver() async throws {
        let content = UNMutableNotificationContent()
        content.title = "myspace upload queue cleared"
        content.body = "The mount reports no staged blocks, active uploads or local writers."
        content.sound = .default
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "juicebar-queue-cleared", content: content, trigger: nil))
    }
}
