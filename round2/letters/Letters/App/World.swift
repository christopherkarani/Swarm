import EventKit
import Foundation
import LettersKit
import Swarm
import SwarmApple

/// Apple's model and this phone's calendar. The screen and the Shortcuts share it. Nothing in it uses the network.
let world = World("phone", models: [.standard: OnDevice()], store: runs).using(PhoneCalendar())

/// Of this app alone, also on a Mac without a sandbox.
private let folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.letters")
private let runs: any RunStore = {
    // Without a place to save, runs last as long as the app is open.
    guard let files = try? FileStore(folder.appendingPathComponent("runs")) else { return MemoryStore() }
    return files
}()

/// Keeps saved letters out of backups, and deletes them after 30 days.
func tidyLetters() async {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var place = folder, values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? place.setResourceValues(values)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("runs").path)) ?? []
    for name in names where !name.hasPrefix(".") {
        guard let run = try? await runs.load(name), run.startedAt < Date(timeIntervalSinceNow: -30 * 86400) else { continue }
        try? await runs.remove(name)
    }
}

private actor PhoneCalendar: DateBook {
    private let store = EKEventStore()

    private func allow() async throws {
        guard (try? await store.requestFullAccessToEvents()) == true else {
            throw Failure(problem: "Letters needs your calendar. Turn on full access in Settings > Privacy & Security > Calendars, and try again")
        }
    }

    func entries(from start: Date, to end: Date) async throws -> [Entry] {
        try await allow()
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).map {
            Entry(title: $0.title ?? "", start: $0.startDate, isAllDay: $0.isAllDay, key: $0.url.flatMap(Self.key))
        }
    }

    func add(_ title: String, _ span: Span, key: String) async throws {
        try await allow()
        guard let calendar = store.defaultCalendarForNewEvents else { throw Failure(problem: "There is no calendar to add to. Choose a default one in Settings > Apps > Calendar") }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = span.start
        event.endDate = span.end
        event.isAllDay = span.isAllDay
        event.calendar = calendar
        event.url = Self.link(key)
        try store.save(event, span: .thisEvent)
    }

    // The key is the same each time one change is tried. The event carries it, so it is found again after a crash.
    private static let start = "letters://event/"
    private static func link(_ key: String) -> URL? { URL(string: start + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) }
    private static func key(_ link: URL) -> String? {
        link.absoluteString.hasPrefix(start) ? String(link.absoluteString.dropFirst(start.count)).removingPercentEncoding : nil
    }
}
