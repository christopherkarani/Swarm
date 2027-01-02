import Foundation
import Swarm

// From what the model called each day to what is put on the calendar.

/// One thing that happens on a day.
@Generable public struct Happening {
    /// A short name for a calendar, such as "Museum trip, year 4".
    public var title: String
    /// Copied from `times`, such as 09:15. Nothing if the letter gives no time for it.
    public var starts: String?
}

/// What the model sees of one day. It is small, so a long letter is no problem for a small model.
@Generable public struct DayToName {
    /// The day, as the letter writes it.
    public var day: String
    /// The sentence with the day in it.
    public var sentence: String
    /// The sentences next to it, in case that one doesn't say what happens.
    public var around: String
    /// The times that the letter gives for this day.
    public var times: [String]
}

@Generable public struct NamedDay {
    public var day: FoundDay
    public var happenings: [Happening]
}

/// One event. The person reads these fields before saying yes.
@Generable public struct SchoolEvent {
    public var title: String
    /// Such as "Friday 5 February 2027".
    public var day: String
    /// For several days in a row.
    public var until: String?
    /// Such as 09:15. Nothing for the whole day.
    public var starts: String?
    public var ends: String?
    /// What the letter says.
    public var letter: String
    public var note: String?
}

/// What the calendar already has.
@Generable public struct SavedEvent {
    public var title: String
    /// Such as "Friday 5 February 2027".
    public var day: String
    public var starts: String?
    /// What the letter said, if this app added it.
    public var letter: String?
}

func whatToName(_ day: FoundDay) -> DayToName {
    DayToName(day: day.written, sentence: day.sentence, around: day.around, times: day.times.map(\.starts))
}

/// When the model declines, the letter's own words are the title.
func ownWords(_ day: FoundDay) -> [Happening] { [Happening(title: short(day.sentence), starts: day.times.first?.starts)] }

private func short(_ text: String) -> String {
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-–\"“”"))
    guard words.count > 70 else { return words }
    let cut = words.prefix(69)
    return (cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) + "…"
}

/// At most one event for each day and time, so that reading a letter again gives the same ones.
func planEvents(_ days: [NamedDay]) -> [SchoolEvent] {
    days.flatMap { named -> [SchoolEvent] in
        let found = named.day
        var times: [String?] = [], titles: [[String]] = []
        for happening in named.happenings {
            let title = short(happening.title)
            guard title.contains(where: \.isLetter) else { continue }
            // Only a time that the letter gives for this day counts.
            var starts = found.times.first { $0.starts == clockTime(happening.starts) }?.starts
            if found.lastDay != nil { starts = nil }
            if let index = times.firstIndex(of: starts) {
                if !titles[index].contains(where: { $0.lowercased() == title.lowercased() }) { titles[index].append(title) }
            } else {
                times.append(starts)
                titles.append([title])
            }
        }
        if times == [nil], found.lastDay == nil { times = [found.times.first?.starts] }
        return zip(times, titles).map { starts, titles in
            var notes = [found.note].compactMap { $0 }
            if found.lastDay != nil, let time = found.times.first { notes.append("The letter gives the time \(time.starts)") }
            return SchoolEvent(
                title: short(titles.prefix(3).joined(separator: " and ")), day: found.day.long, until: found.lastDay?.long, starts: starts,
                ends: starts.flatMap { starts in found.times.first { $0.starts == starts }?.ends }, letter: found.sentence, note: notes.isEmpty ? nil : notes.joined(separator: ". ")
            )
        }
    }
}

/// "9:15" and "09:15" are the same.
private func clockTime(_ text: String?) -> String? {
    guard let parts = text?.trimmingCharacters(in: .whitespaces).split(separator: ":"), parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1].prefix(2)) else { return nil }
    return String(format: "%02d:%02d", hour, minute)
}

func daysOf(_ events: [SchoolEvent]) -> [String] {
    var seen: Set<String> = []
    return events.map(\.day).filter { seen.insert($0).inserted }
}

// MARK: What is there already

/// Year 3 and year 4 can have the same sentence about the same day.
private func numbers(_ text: String) -> Set<String> { Set(text.split { !$0.isNumber }.map(String.init)) }

private func isAlike(_ a: String, _ b: String) -> Bool {
    let one = telling(a), two = telling(b)
    guard numbers(a) == numbers(b), !one.isEmpty, !two.isEmpty else { return a.lowercased() == b.lowercased() }
    return Double(one.intersection(two).count) >= 0.6 * Double(one.union(two).count)
}

private func isFromSameLetter(_ saved: SavedEvent, _ event: SchoolEvent) -> Bool {
    saved.day == event.day && saved.letter.map { isAlike($0, event.letter) } == true
}

/// Whether the calendar has this event: from the same words of a letter, or with the same name.
public func isThere(_ event: SchoolEvent, in saved: [SavedEvent]) -> Bool {
    saved.contains { old in
        guard old.day == event.day else { return false }
        if old.starts == event.starts, isFromSameLetter(old, event) || isAlike(old.title, event.title) { return true }
        // Put in by hand, without a time or with it.
        return old.title.lowercased() == event.title.lowercased() && (old.starts == nil || event.starts == nil)
    }
}

/// The model can pick another of a day's times when it reads the letter again. Then it still is the same event.
func stillMissing(_ events: [SchoolEvent], _ saved: [SavedEvent]) -> [SchoolEvent] {
    events.filter { event in
        if isThere(event, in: saved) { return false }
        let planned = events.filter { $0.day == event.day && $0.letter == event.letter }.count
        return saved.filter { isFromSameLetter($0, event) }.count < planned
    }
}

// MARK: For a calendar

/// When an event is, for a calendar on this phone.
public struct EventTimes: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
}

public func eventTimes(_ event: SchoolEvent, in zone: TimeZone) throws -> EventTimes {
    let calendar = Day.calendar(zone)
    func moment(_ day: Day, _ time: String?) throws -> Date {
        let parts = (time ?? "00:00").split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: parts[0], minute: parts[1])) else {
            throw Failure(problem: "\(event.title) has no clear time")
        }
        return date
    }
    guard let day = Day(long: event.day) else { throw Failure(problem: "\(event.title) has no clear day") }
    guard let starts = event.starts else {
        return try EventTimes(start: moment(day, nil), end: moment(event.until.flatMap(Day.init(long:)) ?? day, nil), isAllDay: true)
    }
    let start = try moment(day, starts)
    return try EventTimes(start: start, end: event.ends.map { try moment(day, $0) } ?? start.addingTimeInterval(3600), isAllDay: false)
}

/// The notes of an event on the calendar. They say where it came from, and that is how it is recognized later.
public func eventNotes(_ event: SchoolEvent) -> String {
    "From a school letter: “\(event.letter)”" + (event.note.map { "\n\($0)" } ?? "")
}

/// What the letter said, from the notes of an event.
public func letterWords(inNotes notes: String?) -> String? {
    guard let notes, notes.hasPrefix("From a school letter: “"), let start = notes.firstIndex(of: "“"), let end = notes.lastIndex(of: "”"), start < end else { return nil }
    return String(notes[notes.index(after: start) ..< end])
}

/// An event on the calendar, as the agent sees it.
public func savedEvent(title: String, start: Date, isAllDay: Bool, notes: String?, in zone: TimeZone) -> SavedEvent {
    let parts = Day.calendar(zone).dateComponents([.hour, .minute], from: start)
    return SavedEvent(title: title, day: Day(start, in: zone).long, starts: isAllDay ? nil : String(format: "%02d:%02d", parts.hour!, parts.minute!), letter: letterWords(inNotes: notes))
}

// MARK: What the person hears at the end

private func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }

func sayResult(_ found: FoundDates, _ named: [NamedDay], _ planned: [SchoolEvent], _ added: [SchoolEvent]) -> String {
    var lines: [String] = []
    if found.days.isEmpty && found.past.isEmpty && found.unclear.isEmpty {
        return "I found no dates in this letter. Nothing was added."
    }
    lines.append(added.isEmpty ? "Nothing was added." : "Added \(count(added.count, "event")) to your calendar.")
    let there = planned.count - added.count
    if there > 0 { lines.append("\(count(there, "event")) \(there == 1 ? "was" : "were") already there.") }
    let without = named.filter { day in !planned.contains { $0.day == day.day.day.long } }.map(\.day.written)
    if !without.isEmpty { lines.append("Left out, because nothing seems to happen then: \(without.joined(separator: ", ")).") }
    if !found.past.isEmpty { lines.append("Already over: \(found.past.joined(separator: ", ")).") }
    if !found.unclear.isEmpty { lines.append("I can't tell which day this is, so please look yourself: \(found.unclear.map { "“\($0)”" }.joined(separator: ", ")).") }
    return lines.joined(separator: "\n")
}

// MARK: Photos

/// Words seen in a photo, and where: from 0 to 1, from the top left.
public struct SeenWords: Sendable {
    public var text: String
    public var left: Double, top: Double, height: Double
    public init(text: String, left: Double, top: Double, height: Double) { self.text = text; self.left = left; self.top = top; self.height = height }
}

/// Puts what stands side by side on one line, so that a table keeps each date next to what happens on it.
public func letterText(from seen: [SeenWords]) -> String {
    var rows: [[SeenWords]] = []
    for words in seen.sorted(by: { $0.top + $0.height / 2 < $1.top + $1.height / 2 }) {
        if let row = rows.last, let first = row.first, abs((first.top + first.height / 2) - (words.top + words.height / 2)) < 0.5 * min(first.height, words.height) {
            rows[rows.count - 1].append(words)
        } else {
            rows.append([words])
        }
    }
    return rows.map { $0.sorted { $0.left < $1.left }.map(\.text).joined(separator: " ") }.joined(separator: "\n")
}
