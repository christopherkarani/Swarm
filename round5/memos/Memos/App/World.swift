import EventKit
import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Apple's model, Apple's speech recognition and this phone's Reminders. The screen and the Shortcut share it.
let world = memoWorld("phone", model: OnDevice(), store: runs, reminders: once) { memo in
    try await AppleEars.words(in: library.sound(of: memo))
}

let library = Library(folder.appendingPathComponent("memos"))
let once = OnceOnly(AppleReminders(), remembering: folder.appendingPathComponent("added.json"))

/// Of this app alone, also on a Mac without a sandbox.
private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.memos")
private let runs: any RunStore = {
    // Without a place to save, runs last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    return MemoryStore()
}()

private actor AppleReminders: RemindersList {
    private let store = EKEventStore()

    private func askForAccess() async throws {
        guard try await store.requestFullAccessToReminders() else { throw Failure(problem: "Allow Reminders in Settings first") }
    }

    private static func mark(_ code: String) -> String { "Memo \(code)" }
    private static func link(_ code: String) -> URL? { URL(string: "memos://memo/\(code)") }

    func count(ofMemo code: String) async throws -> Int {
        try await askForAccess()
        let mark = Self.mark(code), link = Self.link(code)
        // In all lists, done or not. `nil` means that Reminders couldn't say, which is not the same as none.
        let count: Int? = await withCheckedContinuation { continuation in
            // Called on another thread, so it must not belong to this actor.
            store.fetchReminders(matching: store.predicateForReminders(in: nil)) { @Sendable found in
                continuation.resume(returning: found?.count { $0.url == link || $0.notes?.contains(mark) == true })
            }
        }
        guard let count else { throw Failure(problem: "Reminders didn't answer") }
        return count
    }

    func add(_ list: TodoList) async throws {
        try await askForAccess()
        guard let calendar = store.defaultCalendarForNewReminders() else { throw Failure(problem: "Make a list in Reminders first") }
        do {
            for todo in list.tasks {
                let reminder = EKReminder(eventStore: store)
                reminder.calendar = calendar
                reminder.title = todo.task
                reminder.url = Self.link(list.code)
                reminder.notes = "From the voice memo of \(list.memo)\n\(Self.mark(list.code))"
                if let when = todo.when, let due = Due(when) {
                    reminder.dueDateComponents = due.components
                    if due.hour != nil, let date = due.components.date, date > Date() { reminder.addAlarm(EKAlarm(absoluteDate: date)) }
                }
                try store.save(reminder, commit: false)
            }
            // All at once.
            try store.commit()
        } catch {
            store.reset()
            throw error
        }
    }
}
