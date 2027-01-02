import RecipesKit
import Swarm
import SwarmApple
import SwiftUI
import UserNotifications

@main struct RecipesApp: App {
    @State private var cooking = Cooking()

    init() { UNUserNotificationCenter.current().delegate = bell }

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(cooking)
                .task { await DeviceCheck.runIfAsked(checks) }
                .task { await cooking.follow() }
                .task { await cooking.announceTimers() }
        }
    }
}
