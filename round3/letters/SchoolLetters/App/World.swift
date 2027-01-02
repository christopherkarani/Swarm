import EventKit
import Foundation
import ImageIO
import SchoolLettersKit
import Swarm
import SwarmApple
import Vision

/// Apple's model and this device's calendar. The screen and the Shortcuts share it.
let world = World.letters("phone", model: OnDevice(), store: runs, calendar: PhoneCalendar(), phone: { Phone(Date()) }, reading: words(on:))

private let runs: any RunStore = {
    // Of this app alone, also on a Mac without a sandbox.
    var folder = URL.applicationSupportDirectory.appendingPathComponent("com.example.schoolletters")
    // Runs hold the letters. They stay on this phone, also when it is backed up.
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    // Without a place to save, runs last as long as the app is open.
    if let files = try? FileStore(folder.appendingPathComponent("runs")) { return files }
    return MemoryStore()
}()

/// Deletes letters that were done a month ago.
func clearOldLetters() async {
    try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -30 * 86400))
}

/// Reads a photo on this device. Gives nothing when it isn't a picture or has no words.
@Sendable private func words(on photo: Swarm.Image) async throws -> String {
    guard let data = Data(base64Encoded: photo.base64), let source = CGImageSourceCreateWithData(data as CFData, nil),
          let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return "" }
    // Photos are often stored on their side, with a note that says so.
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let turned = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:))
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true
    let seen = try await request.perform(on: picture, orientation: turned ?? .up)
    return SeenLine.page(seen.compactMap { line in
        guard let text = line.topCandidates(1).first?.string else { return nil }
        // Vision counts from the bottom.
        let box = line.boundingBox.cgRect
        return SeenLine(text, left: box.minX, top: 1 - box.maxY, height: box.height)
    })
}

/// The calendar of this phone. An actor, so that nothing else is saved between looking and adding.
private actor PhoneCalendar: DayBook {
    private let store = EKEventStore()

    private func events(on day: Day) async throws -> [EKEvent] {
        guard try await store.requestFullAccessToEvents() else { throw Failure(problem: "Allow SchoolLetters to use your calendar in Settings first") }
        return try starting(on: day)
    }

    private func starting(on day: Day) throws -> [EKEvent] {
        guard let start = day.date(), let end = day.end() else { throw Failure(problem: "\(day.written) isn't a day on this phone") }
        // This also finds what began earlier and is still going on.
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).filter { Day($0.startDate) == day }
    }

    func entries(on day: Day) async throws -> [Entry] { try await events(on: day).map(Self.entry) }

    func has(_ key: String, on day: Day) async throws -> Bool { try await events(on: day).contains { $0.url == Self.link(key) } }

    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) async throws {
        // Access first: from here on nothing waits, so no other event can come in between.
        _ = try await events(on: entry.day)
        if isThere(try starting(on: entry.day).map(Self.entry)) { return }
        guard let calendar = store.defaultCalendarForNewEvents else { throw Failure(problem: "There is no calendar to add to. Choose a default calendar in Settings") }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = entry.title
        event.notes = entry.words
        event.url = Self.link(key)
        if let span = entry.span {
            event.startDate = entry.day.date(at: span.start)
            event.endDate = span.last.date(at: span.end)
        } else {
            // The last day counts in full.
            event.isAllDay = true
            event.startDate = entry.day.date()
            event.endDate = (entry.until ?? entry.day).date()
        }
        try store.save(event, span: .thisEvent, commit: true)
    }

    private static func entry(_ event: EKEvent) -> Entry {
        // Only this app's notes hold the words of a letter.
        let isOurs = event.url?.scheme == "schoolletters"
        return Entry(title: event.title ?? "", day: Day(event.startDate), clock: event.isAllDay ? nil : Hours(from: event.startDate, to: event.endDate), words: isOurs ? event.notes ?? "" : "")
    }

    /// The key is the same each time one change is tried.
    private static func link(_ key: String) -> URL? { URL(string: "schoolletters://event/\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") }
}
