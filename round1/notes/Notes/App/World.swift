import Foundation
import NotesKit
import Swarm
import SwarmApple

/// The person's notes. The screens and the assistant share them.
let book = NoteBook(folder.appendingPathComponent("notes.json"))

/// Apple's model on this iPhone, the notes, and what is remembered. Nothing leaves the phone.
let world = assistantWorld(model: OnDevice(), notes: book, store: runs)

/// Why Apple's model can't answer now, in words for the person.
var modelProblem: String? { OnDevice().problem }

/// Of this app alone, and left out of iCloud and computer backups. Without `isExcludedFromBackup` the notes would be in
/// the person's iCloud backup. The other side of it: they are lost with the phone.
private let folder: URL = {
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.notes", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    return folder
}()

/// Without a place to save, the chat lasts as long as the app is open.
private let runs: any RunStore = {
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    if let files = try? FileStore(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) { return files }
    return MemoryStore()
}()
