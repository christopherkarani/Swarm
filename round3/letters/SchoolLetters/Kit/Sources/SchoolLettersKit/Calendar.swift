import Foundation
import Swarm

/// One event, as this app compares it with what is on the calendar.
public struct Entry: Sendable, Hashable {
    public var title: String
    public var day: Day
    public var until: Day?
    /// Nil for the whole day.
    public var clock: Hours?
    /// What the letter said. Empty for events that didn't come from a letter.
    public var words: String

    public init(title: String, day: Day, until: Day? = nil, clock: Hours? = nil, words: String = "") {
        (self.title, self.day, self.until, self.clock, self.words) = (title, day, until, clock, words)
    }

    /// Nil if the fields weren't written by this app.
    public init?(_ event: SchoolEvent) {
        guard let day = Day(written: event.day) else { return nil }
        self.init(title: event.title, day: day, until: event.until.flatMap(Day.init(written:)), clock: event.time.flatMap(Hours.init(written:)), words: event.letter)
    }

    /// Whether these are one event. A model doesn't give an event the same title every time, so the letter's own words count too.
    public func isSame(as other: Entry) -> Bool {
        guard day == other.day else { return false }
        let isSameLine = Likeness.isSameLine(words, other.words)
        if clock == nil || other.clock == nil || clock?.start == other.clock?.start { return isSameLine || Likeness.isClose(title, other.title) }
        return isSameLine && Likeness.words(title) == Likeness.words(other.title)
    }

    /// Where it starts and ends, in days and minutes after midnight. Nil for whole days.
    public var span: (start: Int, last: Day, end: Int)? {
        guard let clock else { return nil }
        if let until { return (clock.start, until, clock.end ?? 1439) }
        // A letter often names only the start.
        return (clock.start, day, clock.end ?? min(clock.start + 60, 1439))
    }
}

extension SchoolEvent {
    init(_ entry: Entry, check: String?) {
        self.init(title: entry.title, day: entry.day.written, until: entry.until?.written, time: entry.clock?.written, check: check, letter: entry.words)
    }
}

enum Likeness {
    static func words(_ text: String) -> Set<String> {
        let small: Set = ["the", "a", "an", "of", "for", "to", "on", "at", "and", "in", "der", "die", "das", "le", "la"]
        return Set(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(small)
    }

    static func shared(_ a: String, _ b: String) -> Int { words(a).intersection(words(b)).count }
    private static func likeness(_ a: String, _ b: String) -> Double {
        let a = words(a), b = words(b)
        return a.isEmpty || b.isEmpty ? 0 : Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    private static func numbers(_ text: String) -> Set<String> { words(text).filter { $0.allSatisfy(\.isNumber) } }
    /// "Museum" and "Museum trip", but not "Year 3 concert" and "Year 4 concert".
    static func isClose(_ a: String, _ b: String) -> Bool { numbers(a) == numbers(b) && likeness(a, b) >= 0.5 }
    /// A second photo of the same letter is read a little differently.
    static func isSameLine(_ a: String, _ b: String) -> Bool { numbers(a) == numbers(b) && likeness(a, b) >= 0.7 }
}

/// The calendar behind the tools. The app gives the phone's own, and a test gives one in memory.
public protocol DayBook: Sendable {
    /// What starts on this day.
    func entries(on day: Day) async throws -> [Entry]
    /// Whether the event that was saved with this key is there.
    func has(_ key: String, on day: Day) async throws -> Bool
    /// Saves it, unless `isThere` says that the day has it already. Nothing else may be saved between the two.
    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) async throws
}

extension World {
    /// Everything the agent needs. The app, its checks and the tests use this, so they can't differ.
    public static func letters(
        _ name: String, model: any Model, store: any RunStore, calendar: any DayBook,
        phone: @escaping @Sendable () -> Phone, reading photo: @escaping @Sendable (Image) async throws -> String
    ) -> World {
        @Sendable func entry(_ event: SchoolEvent) throws -> Entry {
            guard let entry = Entry(event) else { throw Failure(problem: "“\(event.day)” isn't a day") }
            return entry
        }
        return World(name, models: [.standard: model], store: store)
            .providing(lookAtPhone) { phone() }
            .providing(readPhoto) { image in try await photo(image) }
            .providing(isOnCalendar) { event in
                let entry = try entry(event)
                return try await calendar.entries(on: entry.day).contains { $0.isSame(as: entry) }
            }
            .providing(addEvent, happened: { event, context in
                // After a crash Swarm looks here first, and doesn't add it twice.
                try await calendar.has(context.key, on: entry(event).day) ? Nothing() : nil
            }) { event, context in
                let entry = try entry(event)
                // The same letter may have been read again while this question was open.
                try await calendar.add(entry, key: context.key) { $0.contains { $0.isSame(as: entry) } }
                return Nothing()
            }
    }
}

/// Words on a photo, and where they are: 0 is the left and the top, 1 the right and the bottom.
public struct SeenLine: Sendable {
    public let text: String
    public let left: Double, top: Double, height: Double
    public init(_ text: String, left: Double, top: Double, height: Double) { (self.text, self.left, self.top, self.height) = (text, left, top, height) }

    /// Puts what stands side by side on one line, so that a date in a table stays with its event.
    public static func page(_ lines: [SeenLine]) -> String {
        func middle(_ line: SeenLine) -> Double { line.top + line.height / 2 }
        var rows: [[SeenLine]] = []
        for line in lines.sorted(by: { middle($0) < middle($1) }) {
            if let last = rows.last?.last, abs(middle(line) - middle(last)) < min(line.height, last.height) / 2 { rows[rows.count - 1].append(line) } else { rows.append([line]) }
        }
        return rows.map { $0.sorted { $0.left < $1.left }.map(\.text).joined(separator: "  ") }.joined(separator: "\n")
    }
}
