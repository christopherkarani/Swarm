import Foundation
import RecipesKit
import Swarm
import SwarmApple
import Synchronization
import UserNotifications

/// Of this app alone, also on a Mac without a sandbox.
private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.recipes")
private let runs: any RunStore = {
    // Without a place to save, chats last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    return MemoryStore()
}()

let kitchen = Kitchen(file: folder.appendingPathComponent("kitchen.json"))
let bell = PhoneBell()
/// Apple's model, which only points at lines of the recipe. Nothing leaves the device.
let model = QuickModel(OnDevice())
let world = World("phone", models: [.standard: model], store: runs).cooking(in: kitchen, bell: bell)

/// Timers as notifications, for when the app isn't open. While a conversation is on, the voice announces them instead.
final class PhoneBell: NSObject, Bell, UNUserNotificationCenterDelegate {
    private let isTalking = Mutex(false)

    func talks(_ isOn: Bool) { isTalking.withLock { $0 = isOn } }

    /// Asked with a tap on a recipe, and not when a timer is set with sticky hands.
    func askPermission() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }

    func ring(_ timer: CookTimer) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Time's up"
        content.body = "Your \(timer.title) is over."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, timer.ends.timeIntervalSinceNow), repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: timer.id, content: content, trigger: trigger))
            return true
        } catch { return false }
    }

    func cancel(_ timer: CookTimer) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [timer.id])
        center.removeDeliveredNotifications(withIdentifiers: [timer.id])
    }

    /// The app is open. Without this, iOS would show and play nothing.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(isTalking.withLock { $0 } ? [] : [.banner, .list, .sound])
    }
}
