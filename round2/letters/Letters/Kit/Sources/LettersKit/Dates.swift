import Foundation
import Swarm

// The part that doesn't need a model: which year a date is in, whether it can be right, and what to tell the person.
// Nothing here looks at the clock or the phone's settings, so the same letter on the same day gives the same dates.

public let noWords = "I couldn't read any words in this. Try a sharper photo with more light, or paste the text."

private let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
private let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
private let allDay = "all day"

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

/// A day without a time zone.
struct Day: Comparable {
    let number: Int   // Days since 1970.

    /// Nil for a day that doesn't exist, such as 31 February.
    init?(_ year: Int, _ month: Int, _ day: Int) {
        let parts = DateComponents(year: year, month: month, day: day)
        guard parts.isValidDate(in: utc), let date = utc.date(from: parts) else { return nil }
        number = Int((date.timeIntervalSince1970 / 86400).rounded(.down))
    }

    /// Reads "2027-01-31".
    init?(iso text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(parts[0], parts[1], parts[2])
    }

    /// Reads "Sunday 31 January 2027".
    init?(words text: String) {
        let parts = text.split(separator: " ")
        guard parts.count == 4, let day = Int(parts[1]), let month = months.firstIndex(of: String(parts[2])), let year = Int(parts[3]) else { return nil }
        self.init(year, month + 1, day)
    }

    var parts: DateComponents { utc.dateComponents([.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: Double(number) * 86400)) }
    var weekday: String { weekdays[parts.weekday! - 1] }
    var words: String { "\(weekday) \(parts.day!) \(months[parts.month! - 1]) \(parts.year!)" }
    static func < (a: Day, b: Day) -> Bool { a.number < b.number }
}

public func hasWords(_ text: String) -> Bool { text.filter(\.isLetter).count >= 3 }

/// Turns what the model read into events, and checks it against the letter.
func sortDates(_ found: [FoundDate], _ text: String, _ today: String) throws -> SortedDates {
    guard let now = Day(iso: today) else { throw Failure(problem: "Today's date can't be read: \(today)") }
    let letter = text.lowercased(), numbers = Set(text.split { !$0.isASCII || !$0.isNumber }.compactMap { Int($0) })
    var sorted = SortedDates(events: [], past: 0, unclear: [])

    for date in found {
        let title = date.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty else { continue }
        func unclear(_ why: String) {
            let line = "\(title), \(date.day) \((1 ... 12).contains(date.month) ? months[date.month - 1] : "month \(date.month)"): \(why)"
            if !sorted.unclear.contains(line) { sorted.unclear.append(line) }
        }
        // A model can make up a day, a year or a time. What isn't written in the letter isn't used.
        guard numbers.contains(date.day) else { unclear("the letter doesn't have this date in numbers"); continue }
        let year = date.year.map { $0 < 100 ? $0 + 2000 : $0 }.flatMap { numbers.contains($0) || numbers.contains($0 % 100) ? $0 : nil }
        guard let first = resolve(date.day, date.month, year, near: now) else { unclear("this day doesn't exist"); continue }
        if let said = date.weekday.flatMap({ weekday($0, in: letter) }), said != first.weekday {
            unclear("the letter says \(said), but \(first.words) is a \(first.weekday)")
            continue
        }

        var last = first
        if let day = date.lastDay, numbers.contains(day) {
            let month = date.lastMonth ?? date.month
            // "30 May to 3 June" and "20 December to 4 January" go over an end.
            let choices = [(0, month), (0, date.month + 1), (1, month), (1, 1)].compactMap { Day(first.parts.year! + $0.0, $0.1, day) }
            last = choices.first { $0 >= first } ?? first
        }
        guard last >= now else { sorted.past += 1; continue }

        var time = allDay
        if last == first, let start = minutes(date.starts, in: letter, numbers) {
            time = clock(start)
            if let end = minutes(date.ends, in: letter, numbers), end > start { time += " to \(clock(end))" }
        }
        let event = SchoolEvent(title: title, day: first == last ? first.words : "\(first.words) to \(last.words)", time: time)

        // Letters say the same date twice, often once with the time.
        if let twin = sorted.events.firstIndex(where: { $0.day == event.day && isSame($0, event) }) {
            if sorted.events[twin].time == allDay { sorted.events[twin].time = event.time }
        } else {
            sorted.events.append(event)
        }
    }
    return sorted
}

/// Without a year, it is the next such day, or one of the last three months if the letter is old.
private func resolve(_ day: Int, _ month: Int, _ year: Int?, near now: Day) -> Day? {
    if let year { return Day(year, month, day) }
    let this = now.parts.year!
    return (this - 1 ... this + 1).compactMap { Day($0, month, day) }.first { $0.number >= now.number - 90 }
}

/// The weekday, if it is English and really in the letter. "month" doesn't count as "Mon".
private func weekday(_ said: String, in letter: String) -> String? {
    guard let day = weekdays.first(where: { said.count >= 3 && $0.lowercased().hasPrefix(said.lowercased().prefix(3)) }) else { return nil }
    let isWritten = letter.split { !$0.isLetter }.contains { $0.count >= 3 && (day.lowercased() + "s").hasPrefix($0) }
    return isWritten ? day : nil
}

/// Minutes after midnight for "09:00", "9.30", "3pm" or "3:15 pm", if the letter has that hour.
private func minutes(_ said: String?, in letter: String, _ numbers: Set<Int>) -> Int? {
    guard let said = said?.lowercased() else { return nil }
    let parts = said.split { !$0.isASCII || !$0.isNumber }.compactMap { Int($0) }
    guard var hour = parts.first else { return nil }
    var minute = parts.count > 1 ? parts[1] : 0
    if parts.count == 1, hour >= 100 { (hour, minute) = (hour / 100, hour % 100) }   // 0900
    if said.contains("p"), hour < 12 { hour += 12 }
    if said.contains("a"), hour == 12 { hour = 0 }
    guard (0 ..< 24).contains(hour), (0 ..< 60).contains(minute) else { return nil }
    let isNoon = hour == 12 && (letter.contains("noon") || letter.contains("midday"))
    let isWritten = [hour, (hour + 11) % 12 + 1, hour * 100 + minute].contains { numbers.contains($0) }
    return isWritten || isNoon ? hour * 60 + minute : nil
}

private func clock(_ minutes: Int) -> String {
    func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
    return "\(two(minutes / 60)):\(two(minutes % 60))"
}

// MARK: The same event in other words

private func isSame(_ a: SchoolEvent, _ b: SchoolEvent) -> Bool {
    isSameTitle(a.title, b.title) && (a.time == allDay || b.time == allDay || a.time.prefix(5) == b.time.prefix(5))
}

/// Whether two titles on one day mean the same: "Museum trip" and "Year 4 trip to the museum".
func isSameTitle(_ a: String, _ b: String) -> Bool {
    func words(_ text: String) -> Set<String> {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacing("'", with: "").replacing("’", with: "")
        return Set(plain.split { !$0.isLetter && !$0.isNumber }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) })
    }
    let one = words(a), two = words(b)
    if one == two { return true }
    // Year 4's assembly isn't Year 5's.
    let digits = (one.filter { Int($0) != nil }, two.filter { Int($0) != nil })
    if !digits.0.isEmpty, !digits.1.isEmpty, digits.0.isDisjoint(with: digits.1) { return false }
    let small: Set<String> = ["the", "a", "an", "of", "to", "for", "at", "in", "on", "and", "our", "school", "year", "class"]
    func telling(_ words: Set<String>) -> Set<String> { words.filter { !small.contains($0) && Int($0) == nil } }
    let left = telling(one), right = telling(two)
    guard !left.isEmpty, !right.isEmpty else { return false }
    let shared = left.intersection(right).count
    return shared >= 2 && shared == min(left.count, right.count) || shared * 2 >= left.union(right).count
}

// MARK: What the person hears

func leaveOut(_ events: [SchoolEvent], _ there: [String]) -> [SchoolEvent] {
    zip(events, there).filter { $0.1.isEmpty }.map(\.0)
}

func report(_ added: [SchoolEvent], _ there: [String], _ dates: SortedDates) -> String {
    func count(_ number: Int) -> String { number == 1 ? "1 date" : "\(number) dates" }
    let known = there.filter { !$0.isEmpty }
    var lines: [String] = []
    if !added.isEmpty { lines.append("Added \(count(added.count)) to your calendar.") }
    if !known.isEmpty { lines.append("Already on your calendar: \(known.joined(separator: ", ")).") }
    if dates.past > 0 { lines.append("Left out \(count(dates.past)) in the past.") }
    if !dates.unclear.isEmpty { lines.append("Not added, please check the letter:\n" + dates.unclear.map { "• \($0)" }.joined(separator: "\n")) }
    return lines.isEmpty ? "I found no dates in this letter." : lines.joined(separator: "\n")
}

/// Why a letter wasn't finished, in words for the person. A no isn't a mistake.
public func inWords(_ problem: String) -> String {
    problem.contains("said no to \(addEvent.contract.name)") ? "OK, nothing was added." : problem
}
