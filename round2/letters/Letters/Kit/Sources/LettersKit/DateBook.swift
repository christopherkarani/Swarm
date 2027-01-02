import Foundation
import Swarm

/// What is on a calendar.
public struct Entry: Sendable {
    public var title: String
    public var start: Date
    public var isAllDay: Bool
    /// The key this app gave it. Nil for everything the person or others put there.
    public var key: String?

    public init(title: String, start: Date, isAllDay: Bool, key: String? = nil) {
        self.title = title
        self.start = start
        self.isAllDay = isAllDay
        self.key = key
    }
}

/// When an event is, in one calendar and time zone.
public struct Span: Sendable, Hashable {
    public var start: Date
    /// For an event that takes all day: the start of its last day.
    public var end: Date
    public var isAllDay: Bool
}

/// A calendar this app can read and add to. The phone's own is in App/World.swift, and the tests have one in memory.
public protocol DateBook: Sendable {
    /// Everything that touches this time.
    func entries(from start: Date, to end: Date) async throws -> [Entry]
    /// Throws only when it was certainly not added.
    func add(_ title: String, _ span: Span, key: String) async throws
}

extension SchoolEvent {
    /// - Parameter calendar: Gregorian. Its time zone is where the school is.
    public func span(in calendar: Calendar) throws -> Span {
        let days = day.components(separatedBy: " to ").compactMap { Day(words: $0) }
        guard let first = days.first, let last = days.last, let start = calendar.date(from: first.date), let end = calendar.date(from: last.date) else {
            throw Failure(problem: "This day can't be read: \(day)")
        }
        let times = time.components(separatedBy: " to ").map { $0.split(separator: ":").compactMap { Int($0) } }.filter { $0.count == 2 }
        func at(_ time: [Int]) -> Date? { calendar.date(bySettingHour: time[0], minute: time[1], second: 0, of: start) }
        guard let begins = times.first.flatMap(at) else { return Span(start: start, end: end, isAllDay: true) }
        // Without an end it gets an hour, as the phone's own calendar does.
        let ends = times.count > 1 ? at(times[1]) : nil
        return Span(start: begins, end: ends ?? begins.addingTimeInterval(3600), isAllDay: false)
    }
}

extension Day {
    fileprivate var date: DateComponents { DateComponents(year: parts.year, month: parts.month, day: parts.day) }
}

extension World {
    /// Gives the agent a calendar. The app and the tests share this, so what keeps a date from being added twice is tested.
    public func using(_ book: some DateBook, calendar: Calendar = .gregorianHere, now: @escaping @Sendable () -> Date = { Date() }) -> World {
        @Sendable func same(_ event: SchoolEvent) async throws -> Entry? {
            let span = try event.span(in: calendar)
            return try await onDay(span).first {
                isSameTitle($0.title, event.title) && ($0.isAllDay || span.isAllDay || $0.start == span.start)
            }
        }
        @Sendable func onDay(_ span: Span) async throws -> [Entry] {
            let day = calendar.startOfDay(for: span.start)
            // Not 24 hours: two days a year are shorter or longer.
            return try await book.entries(from: day, to: calendar.date(byAdding: .day, value: 1, to: day)!)
        }
        return providing(today) {
            let parts = calendar.dateComponents([.year, .month, .day], from: now())
            return "\(parts.year!)-\(parts.month!)-\(parts.day!)"
        }
        .providing(findOnCalendar) { event in try await same(event)?.title }
        .providing(addEvent, happened: { event, context in
            // After a crash Swarm looks here first, and doesn't add it twice.
            try await onDay(event.span(in: calendar)).contains { $0.key == context.key } ? Nothing() : nil
        }) { event, context in
            // The yes can come days later, when another letter has put it there.
            if try await same(event) == nil { try await book.add(event.title, event.span(in: calendar), key: context.key) }
            return Nothing()
        }
    }
}

extension Calendar {
    /// Letters count years as 2027, also on a phone that is set to another calendar.
    public static var gregorianHere: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }
}
