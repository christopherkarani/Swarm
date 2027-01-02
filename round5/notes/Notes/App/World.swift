import Foundation
import NotesKit
import Swarm
import SwarmApple
#if canImport(UIKit)
import UIKit
#endif

/// Of this app alone, also on a Mac without a sandbox.
private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.notes")

/// The person's notes.
let noteBook = NoteBook(folder.appendingPathComponent("notes.json"))

/// Apple's model on this phone. `Assistant` refuses any model that isn't on the device.
func openAssistant() throws -> Assistant {
    try Assistant(in: folder.appendingPathComponent("assistant"), model: OnDevice(), notes: noteBook)
}

/// Asks iOS for a little time when the person leaves the app, so that what they just said about themselves is still remembered.
@MainActor func keepAwake() -> @MainActor () -> Void {
    #if canImport(UIKit)
    let time = BackgroundTime()
    return { time.end() }
    #else
    return {}
    #endif
}

#if canImport(UIKit)
@MainActor private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Answering") { [weak self] in self?.end() }
    }

    /// Every task has to be ended, or iOS ends the app.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
