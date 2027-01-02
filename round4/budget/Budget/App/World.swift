import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// The screens and the Shortcut share it. Apple's model only suggests categories, and nothing leaves the device.
let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: runs).providing(books)

let books = BookStore(folder.appendingPathComponent("book.json"), newCurrency: Locale.current.currency?.identifier ?? "EUR")

/// Of this app alone. Its files can't be read while the phone is locked, and aren't copied to iCloud.
private let folder: URL = {
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.budget", isDirectory: true)
    let runs = folder.appendingPathComponent("runs", isDirectory: true), files = FileManager.default
    for place in [folder, runs] {
        try? files.createDirectory(at: place, withIntermediateDirectories: true)
        #if os(iOS)
        // New files in a folder get its protection.
        try? files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: place.path)
        #endif
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    return folder
}()

private let runs: any RunStore = {
    // Without a place to save, runs last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs", isDirectory: true)) { return files }
    return MemoryStore()
}()

/// A finished run keeps a copy of the month it read, so old ones are deleted.
func clearOldRuns() async {
    try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -86400))
}
