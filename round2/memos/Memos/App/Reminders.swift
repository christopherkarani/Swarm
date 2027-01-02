import EventKit
import Foundation
import MemosKit
import Swarm

/// The list in Reminders where new reminders go. Each one carries the mark of its memo.
actor RemindersList: TaskList {
    private let store = EKEventStore()

    static func mark(_ memo: String) -> URL { URL(string: "memos://memo/\(memo)")! }

    private func allow() async throws {
        guard try await store.requestFullAccessToReminders() else { throw Failure(problem: "Allow Reminders for this app in Settings first") }
    }

    func tasks(of memo: String) async throws -> [NewTask]? {
        try await allow()
        let mark = Self.mark(memo), all = store.predicateForReminders(in: nil)
        // EventKit answers on a thread of its own, so its closure may not belong to this actor.
        let found = await withCheckedContinuation { (done: CheckedContinuation<[NewTask], Never>) in
            store.fetchReminders(matching: all) { @Sendable reminders in
                done.resume(returning: (reminders ?? []).filter { $0.url == mark }.map(Self.task))
            }
        }
        return found.isEmpty ? nil : found
    }

    func add(_ tasks: [NewTask], of memo: String) async throws {
        try await allow()
        guard let list = store.defaultCalendarForNewReminders() else { throw Failure(problem: "There is no list in Reminders. Make one first") }
        do {
            for task in tasks {
                let reminder = EKReminder(eventStore: store)
                reminder.calendar = list
                reminder.title = task.title
                reminder.notes = task.note
                reminder.url = Self.mark(memo)
                if let due = Self.due(task) {
                    reminder.dueDateComponents = due
                    // Without an alarm nothing rings at that time.
                    if due.hour != nil, let date = Foundation.Calendar.current.date(from: due) { reminder.addAlarm(EKAlarm(absoluteDate: date)) }
                }
                try store.save(reminder, commit: false)
            }
            try store.commit()
        } catch {
            store.reset()
            // Swarm takes an error to mean that nothing was added, so look.
            if try await self.tasks(of: memo) == nil { throw error }
        }
    }

    /// For the check on a real device.
    func remove(_ memo: String) async throws {
        let mark = Self.mark(memo), all = store.predicateForReminders(in: nil)
        let ids = await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            store.fetchReminders(matching: all) { @Sendable reminders in done.resume(returning: (reminders ?? []).filter { $0.url == mark }.map(\.calendarItemIdentifier)) }
        }
        for id in ids { if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder { try store.remove(reminder, commit: true) } }
    }

    private static func due(_ task: NewTask) -> DateComponents? {
        let day = (task.day ?? "").split(separator: "-").compactMap { Int($0) }
        guard day.count == 3 else { return nil }
        var due = DateComponents(calendar: Foundation.Calendar(identifier: .gregorian), year: day[0], month: day[1], day: day[2])
        let time = (task.time ?? "").split(separator: ":").compactMap { Int($0) }
        if time.count == 2 { (due.hour, due.minute) = (time[0], time[1]) }
        return due
    }

    private static func task(_ reminder: EKReminder) -> NewTask {
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        var day: String?, time: String?
        if let due = reminder.dueDateComponents, let year = due.year, let month = due.month, let number = due.day {
            day = "\(year)-\(two(month))-\(two(number))"
            if let hour = due.hour, let minute = due.minute { time = "\(two(hour)):\(two(minute))" }
        }
        return NewTask(title: reminder.title ?? "", day: day, time: time, note: reminder.notes)
    }
}
