import MemosKit
import Swarm
import SwarmApple
import SwiftUI

@main struct MemosApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task { await DeviceCheck.runIfAsked(checks) }
        }
    }
}
