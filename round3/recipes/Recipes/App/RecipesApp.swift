import RecipesKit
import Swarm
import SwarmApple
import SwiftUI

@main struct RecipesApp: App {
    @State private var cooking = Cooking()
    @Environment(\.scenePhase) private var scene

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(cooking)
                .task { await DeviceCheck.runIfAsked(checks) }
                .task { await cooking.watchTimers() }
        }
        .onChange(of: scene) { _, now in
            switch now {
            // The microphone is never on while the app can't be seen. Timers ring by notification.
            case .background: cooking.breakOff()
            case .active: Task { await cooking.goOn() }
            default: break
            }
        }
    }
}
