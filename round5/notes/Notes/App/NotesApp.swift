import NotesKit
import Swarm
import SwarmApple
import SwiftUI

@main struct NotesApp: App {
    var body: some Scene {
        WindowGroup {
            MainView().task { await DeviceCheck.runIfAsked(checks) }
        }
    }
}
