import CookKit
import Swarm
import SwarmApple
import SwiftUI

@main struct CookApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task { await DeviceCheck.runIfAsked(checks) }
        }
    }
}
