import BudgetKit
import Swarm
import SwarmApple
import SwiftUI

@main struct BudgetApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task {
                await DeviceCheck.runIfAsked(checks)
                await clearOldRuns()
            }
        }
    }
}
