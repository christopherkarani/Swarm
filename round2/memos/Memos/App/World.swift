import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Apple's model, speech recognition and Reminders, all on this device. The screen and the Shortcuts share it.
let world = World("phone", models: [.standard: OnDevice()], store: runs)
    .connecting(library, to: RemindersList()) { try await words(in: $0) }

/// Of this app alone, also on a Mac without a sandbox.
private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.memos")

/// The recordings and what came of them.
let library: MemoLibrary = {
    if let library = try? MemoLibrary(folder.appendingPathComponent("memos")) { return library }
    // Without a place to save, memos last as long as the app is open.
    return try! MemoLibrary(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
}()

let runs: any RunStore = {
    var place = folder.appendingPathComponent("runs")
    guard let files = try? FileStore(place) else { return MemoryStore() }
    // Runs hold what was said, and the backup would take that to iCloud.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? place.setResourceValues(values)
    return files
}()
