import Foundation
import MemosKit
import Swarm
import SwarmApple
import SwiftUI

@main struct MemosApp: App {
    var body: some Scene {
        WindowGroup {
            MainView()
                .task { await DeviceCheck.runIfAsked(checks) }
                // Finished runs hold the words of a memo. The memo itself stays in the list until it is deleted.
                .task { try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -7 * 86400)) }
        }
    }
}
