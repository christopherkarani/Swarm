import LettersKit
import Swarm
import SwarmApple
import SwiftUI

@main struct LettersApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task { await DeviceCheck.runIfAsked(checks) }
        }
    }
}
