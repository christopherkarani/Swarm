import Foundation
import Swarm

// Finds the dates in a letter. This is code and not a model, so a date that isn't in the letter can't come out of it.

/// A time that the letter gives for a day, such as 09:15 to 15:00.
@Generable public struct LetterTime {
    public var starts: String
    public var ends: String?
}

/// One day that the letter names, with the part of the letter around it.
@Generable public struct FoundDay {
    public var day: Day
    /// For several days in a row, such as a holiday.
    public var lastDay: Day?
    /// As the letter writes the day.
    public var written: String
    /// The sentence with the day in it.
    public var sentence: String
    /// That sentence and the ones next to it.
    public var around: String
    public var times: [LetterTime]
    /// What the person should look at before saying yes.
    public var note: String?
}

@Generable public struct FoundDates {
    public var days: [FoundDay]
    /// Days before today.
    public var past: [String]
    /// What is written like a day, but doesn't say which one.
    public var unclear: [String]
}

/// Nothing to read: an empty page, or a photo in which only a few letters were seen.
func isUnreadable(_ letter: String) -> Bool { letter.filter(\.isLetter).count < 12 }

func findDates(_ letter: String, _ today: Today) -> FoundDates {
    var finder = Finder(letter, today)
    return finder.found()
}

// The dot after "Feb." belongs to the word, and the one after "February." ends the sentence.
private let monthWords = "(january|jan\\.?|february|feb\\.?|march|mar\\.?|april|apr\\.?|may|june|jun\\.?|july|jul\\.?|august|aug\\.?|september|sept?\\.?|october|oct\\.?|november|nov\\.?|december|dec\\.?)(?![a-z])"
private let weekdayWords = "(?<![a-z])(monday|mon\\.?|tuesday|tues?\\.?|wednesday|weds?\\.?|thursday|thurs?\\.?|thu\\.?|friday|fri\\.?|saturday|sat\\.?|sunday|sun\\.?)(?![a-z])"
private let dayNumber = "\\d{1,2}(?:\\s?(?:st|nd|rd|th)(?![a-z]))?"
private let yearWords = "(?:,?\\s*(20\\d\\d|['’]\\d\\d)(?!\\d))?"
/// Several days of one month: "8 to 12", "Monday 8 - Friday 12", "5, 6 and 7".
private let dayList = "(\(dayNumber)(?:\\s*(?:,|and|&|to|until|till|-|–|—)\\s*(?:\(weekdayWords),?\\s*)?(?:the\\s+)?\(dayNumber))*)"

struct Hit {
    var range: NSRange
    /// By number. Nil where the group matched nothing.
    var groups: [String?]
}

func hits(_ pattern: String, in text: String) -> [Hit] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else {
        preconditionFailure("Wrong pattern: \(pattern)")
    }
    let whole = NSString(string: text)
    return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { match in
        Hit(range: match.range, groups: (0 ..< match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? nil : whole.substring(with: match.range(at: $0)) })
    }
}

/// A day as it is written, before its year is known.
private struct Mention {
    var range: NSRange
    var day: Int
    /// Nil for "Friday 5th".
    var month: Int?
    var year: Int?
    var weekday: Int?
    /// For "8 to 12 February".
    var lastDay: Int?
    /// Once it is worked out.
    var first: Day?
    var last: Day?
    var note: String?

    var end: Int { range.location + range.length }
}

private struct Finder {
    let text: String
    let whole: NSString
    let today: Today
    var mentions: [Mention] = []
    var unclear: [String] = []

    init(_ letter: String, _ today: Today) {
        text = Finder.joined(letter)
        whole = NSString(string: text)
        self.today = today
    }

    // MARK: The text

    /// Puts sentences together that a photo or a mail cut at the end of a line.
    static func joined(_ letter: String) -> String {
        var lines: [String] = []
        let clean = letter.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        for part in clean.components(separatedBy: "\n") {
            let line = part.trimmingCharacters(in: .whitespaces)
            if let before = lines.last, let last = before.last, let first = line.first, !".!?:".contains(last), first.isLowercase || (before.count >= 45 && first.isLetter && !startsWithDay(line)) {
                lines[lines.count - 1] = before + " " + line
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func startsWithDay(_ line: String) -> Bool { !hits("\\A(?:\(weekdayWords)|\(monthWords)\\s*\\d)", in: line).isEmpty }

    /// The sentences, each on one line of the letter.
    private func units() -> [NSRange] {
        var cuts = Set(hits("\\n+", in: text).map { $0.range.location + $0.range.length })
        for hit in hits("[.!?]\\s+(?=[\\p{Lu}\\d•£$€\"“'‘])", in: text) {
            let at = hit.range.location, before = whole.substring(with: NSRange(location: max(0, at - 5), length: min(5, at)))
            let isShort = !hits("(?<![a-z])(mrs?|ms|dr|st|no|approx|rev|prof|e\\.g|i\\.e)\\z", in: before).isEmpty
            let isInDay = mentions.contains { $0.range.location <= at && $0.end > at + 1 }
            if !isShort, !isInDay { cuts.insert(at + hit.range.length) }
        }
        let ends = (cuts.union([0, whole.length])).sorted()
        return zip(ends, ends.dropFirst()).map { NSRange(location: $0, length: $1 - $0) }
            .filter { !whole.substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: Days as they are written

    private static func month(_ word: String) -> Int? { Day.months.firstIndex { $0.lowercased().hasPrefix(word.lowercased().prefix(3)) }.map { $0 + 1 } }
    private static func weekday(_ word: String?) -> Int? { word.flatMap { word in Day.weekdays.firstIndex { $0.lowercased().hasPrefix(word.lowercased().prefix(3)) } } }
    private static func year(_ word: String?) -> Int? {
        guard let number = word.flatMap({ Int($0.filter(\.isNumber)) }) else { return nil }
        return number < 100 ? 2000 + number : number
    }

    private func isFree(_ range: NSRange) -> Bool { !mentions.contains { NSIntersectionRange($0.range, range).length > 0 } }
    private func before(_ at: Int, _ count: Int = 14) -> String { whole.substring(with: NSRange(location: max(0, at - count), length: min(count, at))) }

    /// "5, 6 and 7", "8 to 12". Leaves out a number in front that isn't a day, such as in "Year 6, 5 February".
    private func days(_ list: String, isCounting: Bool) -> [(day: Int, last: Int?, weekday: Int?)] {
        let numbers = hits("(?:\(weekdayWords),?\\s*)?(?:the\\s+)?(\\d{1,2})", in: list), words = NSString(string: list)
        var links: [String] = []
        for (a, b) in zip(numbers, numbers.dropFirst()) {
            let from = a.range.location + a.range.length
            links.append(words.substring(with: NSRange(location: from, length: b.range.location - from)).lowercased())
        }
        func isRange(_ link: String) -> Bool { ["to", "til", "-", "–", "—"].contains { link.contains($0) } }
        func isAnd(_ link: String) -> Bool { link.contains("and") || link.contains("&") }
        var items = numbers.map { (day: Int($0.groups[2]!)!, last: Int?.none, weekday: Finder.weekday($0.groups[1])) }
        // Commas only list days when an "and" ends the list.
        var start = 0
        for (index, link) in links.enumerated() where link.contains(",") && !isAnd(link) && !isRange(link) && !links[index...].contains(where: isAnd) { start = index + 1 }
        if isCounting, start == 0 {
            guard let first = links.first, first.contains(","), !isAnd(first) else { return [] }
            start = 1
        }
        items.removeFirst(start)
        links.removeFirst(start)
        var result: [(day: Int, last: Int?, weekday: Int?)] = []
        for (index, item) in items.enumerated() {
            if index > 0, isRange(links[index - 1]), let first = result.last, first.last == nil, first.day < item.day {
                result[result.count - 1].last = item.day
            } else {
                result.append(item)
            }
        }
        return result
    }

    private mutating func add(_ hit: Hit, month word: String, list: String, weekday: String?, year: String?) {
        guard isFree(hit.range), let month = Finder.month(word) else { return }
        // "You may 5" and "march 12 children" aren't days.
        let first = word.first.map(\.isUppercase) ?? false
        if ["may", "mar", "mar.", "march"].contains(word.lowercased()), !first { return }
        let lead = before(hit.range.location)
        // "In May 12 children swam"
        if hit.groups[1] == nil, hits("\\A\\d", in: whole.substring(with: hit.range)).isEmpty, !hits("(?<![a-z])(?:in|since|during)\\s+\\z", in: lead).isEmpty { return }
        let isCounting = weekday == nil && !hits("(?:(?<![a-z])(?:years?|class(?:es)?|grades?|rooms?|groups?|ks|stage|forms?|age[sd]?|pages?|yr?s?|bus|unit)\\s*|[£$€]\\s?)\\z", in: lead).isEmpty
        let year = Finder.year(year)
        for (index, item) in days(list, isCounting: isCounting).enumerated() {
            mentions.append(Mention(range: hit.range, day: item.day, month: month, year: year, weekday: item.weekday ?? (index == 0 ? Finder.weekday(weekday) : nil), lastDay: item.last))
        }
    }

    private mutating func findWritten() {
        let notInNumber = "(?<![\\d£$€])(?<!\\d[.:/])(?<![a-z])"
        let noTime = "(?!\\d|[:.]\\d|/|\\s*(?:am|pm|a\\.m|p\\.m|noon)(?![a-z]))"
        func dayFirst(_ finder: inout Finder) {
            // 1 weekday, 2 list, 3 weekday in the list, 4 month, 5 year
            for hit in hits("(?:\(weekdayWords),?\\s*(?:the\\s+)?)?\(notInNumber)\(dayList)[\\s-]*(?:of\\s+)?\(monthWords)\(yearWords)", in: finder.text) {
                finder.add(hit, month: hit.groups[4]!, list: hit.groups[2]!, weekday: hit.groups[1], year: hit.groups[5])
            }
        }
        func monthFirst(_ finder: inout Finder) {
            // 1 weekday, 2 month, 3 list, 4 weekday in the list, 5 year
            for hit in hits("(?:\(weekdayWords),?\\s*)?(?<![a-z])\(monthWords)\\s*(?:the\\s+)?\(dayList)\(noTime)\(yearWords)", in: finder.text) {
                finder.add(hit, month: hit.groups[2]!, list: hit.groups[3]!, weekday: hit.groups[1], year: hit.groups[5])
            }
        }
        if today.dayFirst { dayFirst(&self); monthFirst(&self) } else { monthFirst(&self); dayFirst(&self) }
    }

    private mutating func findNumbers() {
        for hit in hits("(?<!\\d)(20\\d\\d)-(\\d\\d)-(\\d\\d)(?!\\d)", in: text) where isFree(hit.range) {
            mentions.append(Mention(range: hit.range, day: Int(hit.groups[3]!)!, month: Int(hit.groups[2]!)!, year: Int(hit.groups[1]!)!))
        }
        let withYear = "(?:\(weekdayWords),?\\s*)?(?<![\\d/.£$€-])(\\d{1,2})(?:([/.-])(\\d{1,2})\\3(20\\d\\d)|([/.])(\\d{1,2})\\6(\\d\\d))(?![\\d/]|[.-]\\d)"
        for hit in hits(withYear, in: text) where isFree(hit.range) {
            addNumbers(hit, hit.groups[2]!, hit.groups[4] ?? hit.groups[7]!, weekday: hit.groups[1], year: hit.groups[5] ?? hit.groups[8])
        }
        // Without a year, "1/2" is only a day after a word such as "on".
        for hit in hits("(?:\(weekdayWords),?\\s*|(?<![a-z])(?:on|by|before|from|until|date:?)\\s+)(\\d{1,2})/(\\d{1,2})(?![\\d/])", in: text) where isFree(hit.range) {
            addNumbers(hit, hit.groups[2]!, hit.groups[3]!, weekday: hit.groups[1], year: nil)
        }
    }

    private mutating func addNumbers(_ hit: Hit, _ one: String, _ two: String, weekday: String?, year: String?) {
        let a = Int(one)!, b = Int(two)!, weekday = Finder.weekday(weekday), year = Finder.year(year)
        func mention(dayFirst: Bool) -> Mention? {
            guard (1 ... 12).contains(dayFirst ? b : a), (1 ... 31).contains(dayFirst ? a : b) else { return nil }
            return Mention(range: hit.range, day: dayFirst ? a : b, month: dayFirst ? b : a, year: year, weekday: weekday)
        }
        let here = mention(dayFirst: today.dayFirst), other = mention(dayFirst: !today.dayFirst)
        // The weekday says which way round it is meant.
        if let weekday, let other, let here, a != b {
            func fits(_ mention: Mention) -> Bool { resolve(mention, from: today.day)?.weekday == weekday }
            return mentions.append(!fits(here) && fits(other) ? other : here)
        }
        if let mention = here ?? other { mentions.append(mention) }
    }

    /// "Friday 5th", or "Friday 5" at the start of a line.
    private mutating func findWithoutMonth() {
        let noTime = "(?![\\d/]|[:.]\\d|\\s*(?:-\\s*\\d+\\s*)?(?:am|pm|a\\.m|p\\.m|o'clock)(?![a-z]))"
        for hit in hits("(^[\\s•*-]*)?\(weekdayWords),?\\s*(?:the\\s+)?(\\d{1,2})(\\s?(?:st|nd|rd|th)(?![a-z]))?\(noTime)", in: text) where isFree(hit.range) {
            guard hit.groups[1] != nil || hit.groups[4] != nil else { continue }
            mentions.append(Mention(range: hit.range, day: Int(hit.groups[3]!)!, weekday: Finder.weekday(hit.groups[2])))
        }
    }

    // MARK: Which day that is

    /// The one school year that the letter names, such as 2027/28.
    private var schoolYear: Int? {
        let years = Set(hits("(?<!\\d)20(\\d\\d)\\s*[/–-]\\s*(?:20)?(\\d\\d)(?![\\d/-])", in: text).compactMap { hit -> Int? in
            guard let a = Int(hit.groups[1]!), let b = Int(hit.groups[2]!), b == a + 1 else { return nil }
            return 2000 + a
        })
        return years.count == 1 ? years.first : nil
    }

    /// Nil if there is no such day.
    private func resolve(_ mention: Mention, from start: Day) -> Day? {
        guard let month = mention.month else {
            var day = start
            for _ in 0 ..< 300 {
                if day.day == mention.day, day.weekday == mention.weekday { return day }
                day = day.next
            }
            return nil
        }
        if let year = mention.year { return Day(year, month, mention.day) }
        let possible = (start.year - 1 ... start.year + 2).compactMap { Day($0, month, mention.day) }
        let near = possible.filter { abs($0.number - start.number) <= 400 }
        // A weekday fits only one of these years.
        if let weekday = mention.weekday, let fitting = near.filter({ $0.weekday == weekday }).min(by: { abs($0.number - start.number) < abs($1.number - start.number) }) { return fitting }
        if let schoolYear, let inYear = possible.first(where: { $0.year == (month >= 8 ? schoolYear : schoolYear + 1) }) { return inYear }
        // Letters look ahead, and sometimes back a little: "thank you for coming on 3 December".
        return near.first { $0.number >= start.number - 60 }
    }

    private mutating func resolveAll(from start: Day) {
        for index in mentions.indices {
            let mention = mentions[index]
            guard let day = resolve(mention, from: start) else { continue }
            mentions[index].first = day
            if let last = mention.lastDay { mentions[index].last = Day(day.year, day.month, last) }
            if let weekday = mention.weekday, weekday != day.weekday {
                mentions[index].note = "The letter says \(Day.weekdays[weekday]), but this is a \(Day.weekdays[day.weekday])"
            }
        }
        // "21 December to 4 January 2027"
        var index = 0
        while index + 1 < mentions.count {
            let a = mentions[index], b = mentions[index + 1]
            defer { index += 1 }
            guard a.last == nil, b.last == nil, a.end <= b.range.location, let bDay = b.first, let aDay = a.first,
                  !hits("\\A\\s*(?:to|until|till|through|up to|-|–|—)\\s*(?:and including\\s*)?\\z", in: whole.substring(with: NSRange(location: a.end, length: b.range.location - a.end))).isEmpty else { continue }
            var first = aDay, last = bDay
            if a.year == nil, b.year != nil, let month = a.month { first = Day(last.year, month, a.day).flatMap { $0 <= last ? $0 : nil } ?? Day(last.year - 1, month, a.day) ?? first }
            if b.year == nil, last < first, let month = b.month { last = [first.year, first.year + 1].compactMap { Day($0, month, b.day) }.first { $0 >= first } ?? last }
            guard first < last, last.number - first.number < 120 else { continue }
            mentions[index].first = first
            mentions[index].last = last
            mentions[index].range.length = b.end - a.range.location
            if a.weekday == nil || a.weekday == first.weekday { mentions[index].note = nil }
            mentions.remove(at: index + 1)
        }
    }

    /// The day the letter was written, which stands above "Dear parents".
    private func written() -> Int? {
        guard let first = mentions.first, first.lastDay == nil, let day = resolve(first, from: today.day), day.number <= today.day.number else { return nil }
        let line = whole.lineRange(for: first.range), rest = whole.substring(with: line).replacingOccurrences(of: whole.substring(with: first.range), with: "")
        let isAlone = hits("[a-z]+", in: rest).allSatisfy { ["date", "dated", "issued", "sent", "on"].contains($0.groups[0]!.lowercased()) }
        let greeting = hits("^\\s*(?:dear|hello|hi|good (?:morning|afternoon)|to all)(?![a-z])", in: text).first?.range.location
        let isAbove = greeting.map { first.range.location < $0 } ?? (hits("\\n+", in: whole.substring(to: first.range.location)).count < 6)
        return isAbove && (isAlone || (greeting != nil && first.year != nil)) ? 0 : nil
    }

    // MARK: Times

    private struct Time { var range: NSRange; var starts: Int; var ends: Int? }

    private static func text(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    private func times() -> [Time] {
        let half = "(?:\\s*(a\\.?m\\.?|p\\.?m\\.?)(?![a-z]))"
        let one = "(?:(?<![\\d.:/£$€])(?:12\\s*)?(noon|midday)(?![a-z])|(?<![\\d:/£$€])(?<!\\d\\.)(\\d{1,2})(?:([:.])([0-5]\\d))?(?![\\d:/%]|\\.\\d)(?:\\s*(o['’]?clock)|\(half))?)"
        var found: [Time] = []
        var parts: [(range: NSRange, minutes: Int, isSure: Bool, half: String?, hour: Int, hasHalfOrNoon: Bool)] = []
        for hit in hits(one, in: text) where isFree(hit.range) {
            if hit.groups[1] != nil { parts.append((hit.range, 720, true, "p", 12, true)); continue }
            guard let hour = Int(hit.groups[2]!), hour < 24 else { continue }
            let minute = hit.groups[4].flatMap(Int.init) ?? 0, half = hit.groups[6]?.lowercased().prefix(1).description
            if half != nil, !(1 ... 12).contains(hour) { continue }
            let lead = before(hit.range.location, 12)
            let isAfterWord = !hits("(?:(?<![a-z])(?:at|from|time:?|until|till|by|to|between|and)|[-–—])\\s*\\z", in: lead).isEmpty
            let isSure = half != nil || hit.groups[5] != nil || hit.groups[3] == ":" || (hit.groups[3] == "." && isAfterWord)
                // "Friday 5 February 9.15"
                || (hit.groups[3] == "." && mentions.contains { $0.end <= hit.range.location && hit.range.location - $0.end <= 3 })
            // A plain number only counts as part of a range, such as the 9 in "9-10am".
            if !isSure, hit.groups[3] == nil, minute != 0 { continue }
            var minutes = hour * 60 + minute
            switch half {
            case "a": minutes = hour % 12 * 60 + minute
            case "p": minutes = (hour % 12 + 12) * 60 + minute
            // Nobody collects a child at 3:15 in the night.
            default: if (1 ... 6).contains(hour), !hit.groups[2]!.hasPrefix("0") { minutes += 720 }
            }
            parts.append((hit.range, minutes, isSure, half, hour, half != nil))
        }
        var index = 0
        while index < parts.count {
            var a = parts[index]
            index += 1
            if index < parts.count {
                let b = parts[index], from = a.range.location + a.range.length
                let gap = from <= b.range.location ? whole.substring(with: NSRange(location: from, length: b.range.location - from)) : "x"
                if b.isSure, !hits("\\A\\s*(?:-|–|—|to|until|till|and)\\s*\\z", in: gap).isEmpty {
                    let isAnd = gap.contains("and") && hits("(?<![a-z])between\\s*\\z", in: before(a.range.location)).isEmpty
                    if !isAnd {
                        // In "9-10am" and "11-1pm" the first one has the half of the day from the second.
                        if a.half == nil, let half = b.half {
                            let hour = a.hour % 12, minute = a.minutes % 60
                            let late = (hour + 12) * 60 + minute, early = hour * 60 + minute
                            a.minutes = half == "p" && late < b.minutes && a.hour < 13 ? late : early
                        }
                        index += 1
                        found.append(Time(range: NSRange(location: a.range.location, length: b.range.location + b.range.length - a.range.location), starts: a.minutes, ends: b.minutes > a.minutes ? b.minutes : nil))
                        continue
                    }
                }
            }
            if a.isSure { found.append(Time(range: a.range, starts: a.minutes, ends: nil)) }
        }
        return found
    }

    /// How far a time is from a day in the same sentence. "and" and commas separate more than other words.
    private func distance(_ time: Time, _ mention: Mention) -> Int {
        let end = time.range.location + time.range.length
        let gap = time.range.location >= mention.end ? NSRange(location: mention.end, length: time.range.location - mention.end) : NSRange(location: end, length: max(0, mention.range.location - end))
        let words = whole.substring(with: gap)
        return gap.length + 30 * hits("[,;]|(?<![a-z])(?:and|but|then)(?![a-z])", in: words).count
    }

    // MARK: All together

    mutating func found() -> FoundDates {
        findWritten()
        findNumbers()
        findWithoutMonth()
        mentions.sort { $0.range.location < $1.range.location }

        var start = today.day, header: NSRange?
        if let index = written(), let day = resolve(mentions[index], from: today.day) {
            start = day
            header = mentions[index].range
            mentions.remove(at: index)
        }
        resolveAll(from: start)
        let units = units(), times = times()
        func unit(of range: NSRange) -> Int { units.firstIndex { NSLocationInRange(range.location, $0) } ?? 0 }
        func words(_ index: Int) -> String { whole.substring(with: units[index]).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        let homes = mentions.map { unit(of: $0.range) }
        let headerHome = header.map { unit(of: $0) }

        /// Which mentions each time belongs to.
        var owners: [[Int]] = []
        for time in times {
            let home = unit(of: time.range)
            let here = homes.indices.filter { homes[$0] == home }
            if let nearest = here.min(by: { distance(time, mentions[$0]) < distance(time, mentions[$1]) }) {
                // "5 and 6 February at 9am" is one place in the letter with two days.
                owners.append(here.filter { mentions[$0].range == mentions[nearest].range })
            } else if !hits("\(weekdayWords)\\s*(?:-|–|to)\\s*\(weekdayWords)|(?<![a-z])(?:every|each|daily|office|open)(?![a-z])", in: words(home)).isEmpty {
                // "Mon-Fri 9am-5pm" is about the office.
                owners.append([])
            } else if let before = homes.indices.last(where: { homes[$0] < home && home - homes[$0] <= 4 }) {
                owners.append(homes.indices.filter { mentions[$0].range == mentions[before].range })
            } else {
                let after = homes.indices.first { homes[$0] > home && homes[$0] - home <= 2 }
                owners.append(homes.indices.filter { index in after.map { mentions[index].range == mentions[$0].range } ?? false })
            }
        }

        var days: [FoundDay] = [], past: [String] = []
        for (index, mention) in mentions.enumerated() {
            let written = whole.substring(with: mention.range).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            guard let day = mention.first, mention.lastDay == nil || mention.last != nil else { unclear.append(written); continue }
            guard (mention.last ?? day) >= today.day else { past.append(mention.last.map { "\(day.long) to \($0.long)" } ?? day.long); continue }
            let home = homes[index]
            func isOther(_ unit: Int) -> Bool { unit == headerHome || homes.contains(unit) && !mentions.indices.contains { homes[$0] == unit && mentions[$0].first == day } }
            var from = home, to = home
            while from > 0, home - from < 2, !isOther(from - 1) { from -= 1 }
            while to + 1 < units.count, to - home < 4, !isOther(to + 1) { to += 1 }
            let own = excerpt(units[home], mention.range)
            let around = (from ... to).map { $0 == home ? own : String(words($0).prefix(250)) }.joined(separator: "\n")
            // "Date: 5 February" says too little by itself.
            var sentence = own
            if telling(own).count < 2 {
                sentence = (max(from, home - 1) ... min(to, home + 1)).map { $0 == home ? own : String(words($0).prefix(150)) }.joined(separator: " ")
            }
            let own_times = times.indices.filter { owners[$0].contains(index) }.sorted { a, b in
                // Those in the same sentence come first.
                let x = unit(of: times[a].range) == home, y = unit(of: times[b].range) == home
                return x == y ? a < b : x
            }.map { LetterTime(starts: Finder.text(times[$0].starts), ends: times[$0].ends.map(Finder.text)) }
            if let same = days.firstIndex(where: { $0.day == day && $0.lastDay == mention.last }) {
                if !days[same].around.contains(own) { days[same].around = String((days[same].around + "\n" + around).prefix(1500)) }
                for time in own_times where !days[same].times.contains(where: { $0.starts == time.starts }) { days[same].times.append(time) }
                days[same].note = days[same].note ?? mention.note
            } else {
                var kept: [LetterTime] = []
                for time in own_times where !kept.contains(where: { $0.starts == time.starts }) { kept.append(time) }
                days.append(FoundDay(day: day, lastDay: mention.last, written: written, sentence: sentence, around: around, times: kept, note: mention.note))
            }
        }
        for hit in hits("(?<!every )(?<!each )(?<![a-z])(?:tomorrow(?! night's)|(?:next|this|on|by|until)\\s+\(weekdayWords))(?!\\s*(?:the\\s+)?\\d)(?![a-z])", in: text) where isFree(hit.range) {
            // "On Friday" after "Friday 5 February" is the same day.
            if let weekday = Finder.weekday(hit.groups[1]), mentions.contains(where: { $0.first?.weekday == weekday }) { continue }
            unclear.append(hit.groups[0]!.replacingOccurrences(of: "\n", with: " "))
        }
        var seen: Set<String> = []
        return FoundDates(days: days.sorted { $0.day < $1.day }, past: past.filter { seen.insert($0).inserted }, unclear: unclear.filter { seen.insert($0.lowercased()).inserted })
    }

    /// The sentence, or the part of it next to the day when it is very long.
    private func excerpt(_ unit: NSRange, _ day: NSRange) -> String {
        let end = unit.location + unit.length
        let from = max(unit.location, day.location - 250), to = max(min(end, day.location + day.length + 250), from)
        var part = NSRange(location: from, length: to - from)
        if part.length < unit.length { part = whole.rangeOfComposedCharacterSequences(for: part) }
        return whole.substring(with: part).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// The words of a sentence that say what it is about: without days, months and little words.
func telling(_ text: String) -> Set<String> {
    let little: Set<String> = ["a", "an", "the", "on", "at", "in", "of", "to", "and", "for", "from", "until", "by", "is", "are", "will", "be", "we", "our", "your", "you", "this", "that", "with", "date", "time", "when", "am", "pm", "st", "nd", "rd", "th"]
    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    return Set(words.filter { word in
        if little.contains(word) || word.allSatisfy(\.isNumber) || word.first?.isNumber == true { return false }
        let isDay = (Day.weekdays + Day.months).contains { let name = $0.lowercased(); return name == word || name.prefix(3) == word }
        return !isDay
    })
}
