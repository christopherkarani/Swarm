import BudgetKit
import Swarm
import SwarmApple
import SwiftUI

@main struct BudgetApp: App {
    var body: some Scene {
        WindowGroup {
            MainView()
                .coveredWhenAway()
                .task {
                    await DeviceCheck.runIfAsked(checks)
                    await tidyRuns()
                }
        }
    }
}

/// The app switcher keeps a picture of the screen. It shouldn't show any sums.
private struct Cover: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        #if os(iOS)
        content.overlay { if phase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
        #else
        content
        #endif
    }
}

extension View {
    /// For each screen and each sheet, as a sheet lies above what is under it.
    func coveredWhenAway() -> some View { modifier(Cover()) }
}
