import NotesKit
import Swarm
import SwarmApple
import SwiftUI
#if os(iOS)
import UIKit
#endif

@main struct NotesApp: App {
    @State private var parts = Parts.open()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            switch parts {
            case .success(let parts):
                MainView(notebook: parts.notebook, assistant: parts.assistant)
                    .task {
                        if await DeviceCheck.runIfAsked(checks) { return }
                        await parts.assistant.open()
                    }
                    .onChange(of: phase) { if phase == .background { finishLearning(parts.assistant) } }
            case .failure(let error):
                // Never goes on without them, so that nothing is written over.
                ContentUnavailableView("Your notes can't be opened", systemImage: "exclamationmark.triangle", description: Text("\(error)"))
            }
        }
    }

    /// Asks iOS for a moment to remember what was said last, before the app is paused.
    private func finishLearning(_ assistant: Assistant) {
        #if os(iOS)
        let time = BackgroundTime()
        time.begin()
        Task {
            await assistant.learned()
            time.end()
        }
        #endif
    }
}

#if os(iOS)
@MainActor private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() { id = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { self.end() } } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
