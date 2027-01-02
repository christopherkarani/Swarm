import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// The screen, Siri and the Action button share this book and this World. Apple's model only suggests categories. Without
/// it, such as on an older iPhone, everything else works the same.
let book = BookFile(folder.appendingPathComponent("book.json"), currency: Currency(Locale.current.currency?.identifier ?? "USD"))
let world = budgetWorld("phone", model: OnDevice().failingAtOnce(), store: runs, book: book)

/// Of this app alone, unreadable while the phone is locked, and left out of iCloud's backup: everything stays on the phone.
private let folder: URL = {
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.budget", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #if os(iOS)
    // Files that are made in it, such as saved runs, take this over.
    try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
    #endif
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    return folder
}()
private let runs: any RunStore = {
    // Without a place to save, runs last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    return MemoryStore()
}()

/// What to tell the person about an error.
func explained(_ error: any Error) -> String { (error as? Failure)?.problem ?? error.localizedDescription }
