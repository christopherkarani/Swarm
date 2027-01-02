import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// Of this app alone, also on a Mac without a sandbox. It is left out of backups, so it never leaves the phone.
private let folder: URL = {
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.budget")
    let files = FileManager.default
    try? files.createDirectory(at: folder.appendingPathComponent("runs"), withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    #if os(iOS)
    // New files in a folder are protected as it is: they can't be read while the phone is locked.
    for path in [folder.path, folder.appendingPathComponent("runs").path] {
        try? files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
    }
    #endif
    return folder
}()

let bookFile = folder.appendingPathComponent("book.json")
let keeper = Keeper(bookFile, currency: Locale.current.currency?.identifier ?? "USD", options: .completeFileProtection)

private let runs: any RunStore = {
    // Without a place to save, runs last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    return MemoryStore()
}()

/// Apple's model on this phone, and nothing else. The screen, Siri and the Action button share it.
let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: runs).keeping(keeper)

func tidyRuns() async { await world.tidy(folder.appendingPathComponent("runs")) }

func deleteEverything() async throws {
    try await world.forget(.owner)
    try await keeper.deleteEverything()
}
