import EventKit
import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Apple's model and speech recognition on this device, and its Reminders. What the World allows is in `memoWorld`, in Kit.
let world = memoWorld(model: OnDevice(), library: library, reminders: reminders, store: runs) { file in
    try await AppleEars.words(in: file)
}

let library = Library(folder.appendingPathComponent("memos"))
let reminders = Reminders()

/// Of this app alone, also on a Mac without a sandbox. Left out of backups, because those can go to iCloud.
private let folder: URL = {
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.memos")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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

/// The person's own Reminders. The mark of a task is in its notes, where it can be found again after a crash.
actor Reminders: ReminderList {
    private let store = EKEventStore()

    private func allow() async throws {
        guard try await store.requestFullAccessToReminders() else {
            throw Failure(problem: "This app may not use Reminders", fix: "Allow it in Settings, and try again")
        }
    }

    func has(_ mark: String) async throws -> Bool {
        try await allow()
        let all = store.predicateForReminders(in: nil)
        return try await withCheckedThrowingContinuation { (answer: CheckedContinuation<Bool, any Error>) in
            // EventKit calls this on a queue of its own.
            store.fetchReminders(matching: all) { @Sendable found in
                // Nothing at all means that it couldn't look, which isn't the same as not there.
                guard let found else { return answer.resume(throwing: Failure(problem: "Reminders can't be read now")) }
                answer.resume(returning: found.contains { Self.holds($0.notes, mark) })
            }
        }
    }

    func add(_ task: NewTask) async throws {
        try await allow()
        guard let list = store.defaultCalendarForNewReminders() else {
            throw Failure(problem: "There is no list in Reminders", fix: "Make one there, and try again")
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = task.title
        reminder.calendar = list
        reminder.notes = [task.said.map { "Said: \($0)" }, task.from].compactMap { $0 }.joined(separator: "\n")
        if let due = task.dueParts {
            // The clock time that was said, wherever the phone is by then.
            reminder.dueDateComponents = due
            if due.hour != nil, let date = Calendar(identifier: .gregorian).date(from: due), date > Date() {
                reminder.addAlarm(EKAlarm(absoluteDate: date))
            }
        }
        try store.save(reminder, commit: true)
    }

    /// For `--check`: takes away what the check added.
    func remove(_ mark: String) async throws {
        try await allow()
        let all = store.predicateForReminders(in: nil)
        let ids = await withCheckedContinuation { (answer: CheckedContinuation<[String], Never>) in
            store.fetchReminders(matching: all) { @Sendable found in
                answer.resume(returning: (found ?? []).filter { Self.holds($0.notes, mark) }.map(\.calendarItemIdentifier))
            }
        }
        for id in ids {
            if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder { try store.remove(reminder, commit: true) }
        }
    }

    /// As a whole word: the mark of task 1 is also the start of the mark of task 10.
    private static func holds(_ notes: String?, _ mark: String) -> Bool {
        notes?.split(whereSeparator: \.isWhitespace).contains { $0 == mark } == true
    }
}
