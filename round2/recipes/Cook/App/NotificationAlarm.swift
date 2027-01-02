import CookKit
import Foundation
import UserNotifications

/// Rings when a timer ends, also when the app is closed or the phone is locked.
final class NotificationAlarm: NSObject, Alarm, UNUserNotificationCenterDelegate {
    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asked when cooking begins, and not when a timer is wanted with both hands full.
    static func askToRing() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }

    func set(_ timer: KitchenTimer) async {
        let content = UNMutableNotificationContent()
        content.title = "Time's up"
        content.body = timer.label
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, timer.ends.timeIntervalSinceNow), repeats: false)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: timer.id, content: content, trigger: trigger))
    }

    func cancel(_ ids: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
