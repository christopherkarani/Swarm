import Foundation
import RecipesKit
import Swarm
import SwarmApple
import UserNotifications

/// The recipes, the place in each and the timers. In this app's own folder, and nowhere else.
let kitchen = Kitchen(folder: URL.applicationSupportDirectory.appendingPathComponent("com.example.recipes"))

/// Commands are English words, whatever the phone's language is.
let english = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")

/// Apple's own model. Nothing leaves the phone. Nobody at a stove waits longer than a few seconds.
let model = HurriedModel(OnDevice(temperature: 0, seconds: 8))
let headset = Headset(ears: AppleEars(locale: english), mouth: AppleMouth(locale: english), hurrying: model)
let world = cookingWorld("phone", kitchen, model: model, alarms: NotificationAlarms())

/// Rings when the app is closed or the phone is locked. While the app is open, it says by itself that the time is up.
struct NotificationAlarms: Alarms {
    /// Asked before cooking begins, so that no alert waits for a tap in the middle of it.
    static func askOnce() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func set(_ timer: KitchenTimer) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Time's up!"
        content.body = "The \(timer.name) is done."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, timer.end.timeIntervalSinceNow), repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: timer.id, content: content, trigger: trigger))
            return true
        } catch { return false }
    }

    func cancel(_ timer: KitchenTimer) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [timer.id])
        center.removeDeliveredNotifications(withIdentifiers: [timer.id])
    }
}
