import Foundation
import NotesKit
import Swarm
import SwarmApple

/// The notes and their assistant, with Apple's model. All files stay in this app's own folder on this device.
@MainActor struct Parts {
    let notebook: Notebook
    let assistant: Assistant

    static func open() -> Result<Parts, any Error> {
        do { return .success(try Parts()) } catch { return .failure(error) }
    }

    private init() throws {
        var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        // What is made in here later is locked too, until the phone was unlocked once after it started.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
        #endif
        // A backup in iCloud would take notes and chats off the phone.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        notebook = try Notebook(folder.appendingPathComponent("notes.json"))
        assistant = try Assistant(notesWorld(model: OnDevice(), store: FileStore(folder.appendingPathComponent("runs")), notes: notebook))
    }
}
