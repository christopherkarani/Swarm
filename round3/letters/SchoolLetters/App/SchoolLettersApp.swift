import SchoolLettersKit
import Swarm
import SwarmApple
import SwiftUI

@main struct SchoolLettersApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task { await DeviceCheck.runIfAsked(checks) }
        }
    }
}
