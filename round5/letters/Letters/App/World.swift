import EventKit
import Foundation
import LettersKit
import Swarm
import SwarmApple

/// Apple's model and this device's calendar. The screen and the Shortcut share it. Nothing in it uses the internet.
let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], mayReach: .nowhere, store: runs)
    .providing(lookAtClock) { Today(day: Day(Date(), in: .current), dayFirst: writesDayFirst()) }
    .providing(whatsOn) { days in try await calendar.events(on: days) }
    .providing(addEvent, happened: { event, context in
        // After a crash Swarm looks here first, and doesn't add it twice.
        try await calendar.has(event, key: context.key) ? Nothing() : nil
    }) { event, context in
        try await calendar.add(event, key: context.key)
        return Nothing()
    }

/// Letters are private, and a run keeps the letter it read. Call this when the app opens.
func forgetOldLetters() async { try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -2 * 86400)) }

private let calendar = PhoneCalendar()
private let runs: any RunStore = {
    // Of this app alone, also on a Mac without a sandbox.
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.letters")
    // Without a place to save, runs last as long as the app is open.
    guard let files = try? FileStore(folder.appendingPathComponent("runs")) else { return MemoryStore() }
    // Letters don't go into the phone's backup either.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    return files
}()

/// Whether 3/4 is the 3rd of April in this region.
private func writesDayFirst() -> Bool {
    let order = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "d/M"
    guard let day = order.firstIndex(of: "d"), let month = order.firstIndex(of: "M") else { return true }
    return day < month
}

private actor PhoneCalendar {
    private let store = EKEventStore()

    private func open() async throws {
        guard try await store.requestFullAccessToEvents() else {
            throw Failure(problem: "Letters may not use your calendar. Allow it in Settings, under Privacy & Security, Calendars. Nothing was added")
        }
    }

    private func found(on day: String) throws -> [EKEvent] {
        guard let day = Day(long: day) else { throw Failure(problem: "\(day) isn't a day") }
        let days = Day.calendar(.current)
        guard let start = days.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
              // Not every day has 24 hours.
              let end = days.date(byAdding: .day, value: 1, to: start) else { throw Failure(problem: "\(day.long) isn't on this calendar") }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
    }

    private func saved(on day: String) throws -> [SavedEvent] {
        try found(on: day).map { savedEvent(title: $0.title ?? "", start: $0.startDate, isAllDay: $0.isAllDay, notes: $0.notes, in: .current) }
    }

    func events(on days: [String]) async throws -> [SavedEvent] {
        try await open()
        return try days.flatMap { try saved(on: $0) }
    }

    /// The key is the same each time one change is tried.
    func has(_ event: SchoolEvent, key: String) async throws -> Bool {
        try await open()
        return try found(on: event.day).contains { $0.url == Self.link(key) } || isThere(event, in: saved(on: event.day))
    }

    func add(_ event: SchoolEvent, key: String) async throws {
        try await open()
        // From here on nothing waits, so two readings of one letter can't both get past this line.
        if try isThere(event, in: saved(on: event.day)) { return }
        guard let home = store.defaultCalendarForNewEvents else { throw Failure(problem: "There is no calendar on this device to add to") }
        let times = try eventTimes(event, in: .current)
        let new = EKEvent(eventStore: store)
        new.title = event.title
        new.startDate = times.start
        new.endDate = times.end
        new.isAllDay = times.isAllDay
        new.notes = eventNotes(event)
        new.calendar = home
        new.url = Self.link(key)
        try store.save(new, span: .thisEvent)
    }

    private static func link(_ key: String) -> URL? { URL(string: "letters://event/\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") }
}
