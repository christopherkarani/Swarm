import Foundation

/// A date as a letter writes it.
struct Mention {
    var day: Day
    /// The last day, for "12-14 March".
    var until: Day?
    /// The weekday that the letter names, when this day is another one.
    var wrongWeekday: String?
    var range: NSRange
}

/// Finds the dates and times in a letter, without a model. A model names the events, and only dates that are found here count.
///
/// Month names are known in English, German, French, Spanish, Italian, Dutch and Portuguese. Dates in digits work in any language.
struct LetterText {
    /// A sentence, or a line of a list.
    struct Unit {
        let range: NSRange
        let words: String
    }

    let text: String
    private(set) var mentions: [Mention] = []
    private(set) var units: [Unit] = []
    private let source: NSString
    /// The same text, with every date blanked out, so that no part of a date is taken for a time.
    private var withoutDates = ""
    private let isMonthFirst: Bool

    init(_ raw: String, _ phone: Phone) {
        text = LetterText.tidy(raw)
        source = text as NSString
        var found = Raw.all(in: text)
        isMonthFirst = LetterText.isMonthFirst(found, phone.monthFirst)
        for index in found.indices { found[index].settle(isMonthFirst) }
        found.removeAll { $0.month == 0 }
        LetterText.joinRanges(&found, source)
        let today = Day(phone.year, phone.month, phone.day)!
        let head = LetterText.head(found, source, today)
        mentions = found.compactMap { $0.mention(today: today, head: head) }
        let blank = NSMutableString(string: text)
        for one in found { blank.replaceCharacters(in: one.range, with: String(repeating: " ", count: one.range.length)) }
        withoutDates = blank as String
        units = LetterText.units(source, found.map(\.range))
    }

    static func tidy(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for space in ["\u{00A0}", "\u{202F}", "\u{2009}", "\t"] { text = text.replacingOccurrences(of: space, with: " ") }
        return text
    }

    // MARK: Around a date

    private func unit(of mention: Mention) -> Int { units.firstIndex { NSLocationInRange(mention.range.location, $0.range) } ?? 0 }
    private func hasDate(_ unit: Unit) -> Bool { mentions.contains { NSIntersectionRange($0.range, unit.range).length > 0 } }

    /// The sentence or line with this date. When the date stands alone, also the line it belongs to.
    private func around(_ mention: Mention) -> [Unit] {
        guard !units.isEmpty else { return [] }
        let index = unit(of: mention), rest = (withoutDates as NSString).substring(with: units[index].range)
        guard !rest.contains(where: \.isLetter) else { return [units[index]] }
        if index + 1 < units.count, !hasDate(units[index + 1]) { return [units[index], units[index + 1]] }
        if index > 0, !hasDate(units[index - 1]) { return [units[index - 1], units[index]] }
        return [units[index]]
    }

    /// What the letter says about this date, for the person to compare.
    func words(about mention: Mention) -> String {
        let all = around(mention).map(\.words).joined(separator: " ")
        guard all.count > 240 else { return all }
        // The part with the date in it, and not just the start.
        let date = source.substring(with: mention.range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let before = all.range(of: date).map { all.distance(from: all.startIndex, to: $0.lowerBound) } ?? 0
        let start = max(0, min(before - 100, all.count - 240))
        return (start > 0 ? "…" : "") + all.dropFirst(start).prefix(240) + (start + 240 < all.count ? "…" : "")
    }

    /// The time of an event on this day. What the model says counts only if the letter has that time where it can belong to this date.
    func clock(for mention: Mention, said: String?) -> Hours? {
        let near = around(mention), plain = withoutDates as NSString
        let here = near.flatMap { LetterText.clocks(in: plain.substring(with: $0.range)) }
        let elsewhere = units.filter { !hasDate($0) }.flatMap { LetterText.clocks(in: plain.substring(with: $0.range)) }
        if let wanted = said.flatMap({ LetterText.clocks(in: LetterText.tidy($0)).first }) {
            let options = here.isEmpty ? elsewhere : here
            if let exact = options.first(where: { $0.start == wanted.start }) { return exact }
            if let close = options.first(where: { $0.start % 720 == wanted.start % 720 }) { return close }
        }
        let dates = mentions.count { one in near.contains { NSIntersectionRange($0.range, one.range).length > 0 } }
        return dates == 1 ? here.first : nil
    }

    /// The dates in what a model copied from the letter, as they are in the letter.
    func mentions(like said: String) -> [Mention] {
        var wanted = Raw.all(in: LetterText.tidy(said))
        for index in wanted.indices { wanted[index].settle(isMonthFirst) }
        var found: [Mention] = []
        for one in wanted where one.month > 0 {
            var same = mentions.filter { mention in
                if mention.day.month == one.month, mention.day.day == one.day { return true }
                return mention.until.map { $0.month == one.month && $0.day == one.day } ?? false
            }
            let sameYear = same.filter { $0.day.year == one.year }
            if !sameYear.isEmpty { same = sameYear }
            for mention in same where !found.contains(where: { $0.range == mention.range && $0.day == mention.day }) { found.append(mention) }
        }
        return found
    }

    /// Days that are named without a date, such as "next Friday". Which day that is depends on when the letter was written.
    var vague: [String] {
        let pattern = "\\b(?:(?:next|this|on|by|every|nächsten|nächste|am|diesen)\\s+(?:\(Names.weekday))\\b|tomorrow\\b|morgen\\b|demain\\b|next week\\b|nächste Woche\\b)"
        var found: [String] = []
        for match in matches(pattern, withoutDates) {
            let words = (withoutDates as NSString).substring(with: match.range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !found.contains(words) { found.append(words) }
        }
        return found
    }

    // MARK: Years

    /// 3/12 is 3 December or March 12. Another date in the letter often settles it. Otherwise it is as on this phone.
    private static func isMonthFirst(_ found: [Raw], _ phone: Bool) -> Bool {
        let open = found.filter { $0.month == 0 }
        if open.contains(where: { $0.first > 12 }) { return false }
        if open.contains(where: { $0.second > 12 }) { return true }
        for one in open {
            guard let weekday = one.weekday, let year = one.year else { continue }
            let dayFirst = Day(year, one.second, one.first)?.weekday == weekday, monthFirst = Day(year, one.first, one.second)?.weekday == weekday
            if dayFirst != monthFirst { return monthFirst }
        }
        return phone
    }

    /// The day the letter was written, when it stands on a line of its own above everything else.
    private static func head(_ found: [Raw], _ source: NSString, _ today: Day) -> Day? {
        guard let first = found.first, let year = first.year, let day = Day(year, first.month, first.day), day <= today, first.until == nil else { return nil }
        let line = source.lineRange(for: first.range)
        let rest = source.substring(with: line).replacingOccurrences(of: source.substring(with: first.range), with: " ")
        return rest.split(whereSeparator: \.isWhitespace).count <= 3 ? day : nil
    }

    /// Makes one of "29 March to 12 April".
    private static func joinRanges(_ found: inout [Raw], _ source: NSString) {
        var index = 0
        while index + 1 < found.count {
            let a = found[index], b = found[index + 1], end = NSMaxRange(a.range)
            if a.until == nil, b.until == nil, b.range.location > end {
                let between = source.substring(with: NSRange(location: end, length: b.range.location - end))
                if !matches("^\\s*(?:\(Names.to))\\s*(?:the\\s*)?$", between).isEmpty {
                    found[index].until = (b.year, b.month, b.day)
                    found[index].range.length = NSMaxRange(b.range) - a.range.location
                    found.remove(at: index + 1)
                }
            }
            index += 1
        }
    }

    // MARK: Sentences

    private static func units(_ source: NSString, _ dates: [NSRange]) -> [Unit] {
        var cuts: [Int] = []
        let isInDate = { (place: Int) in dates.contains { place > $0.location && place < NSMaxRange($0) } }
        for match in matches("\\n[ ]*\\n\\s*|\\n|[.!?][)\"”]?\\s+(?=[\\p{Lu}•\\d\"“])", source as String) {
            let place = match.range.location, end = NSMaxRange(match.range), cut = source.substring(with: match.range)
            guard !isInDate(place), !isInDate(end - 1) else { continue }
            let before = source.substring(to: place)
            if cut.hasPrefix("\n"), cut.filter({ $0 == "\n" }).count == 1 {
                // A line that was only broken to fit the page.
                let line = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
                let next = end < source.length ? source.substring(with: source.rangeOfComposedCharacterSequence(at: end)).first : nil
                let isOpen = line.last.map { !".!?:;".contains($0) } ?? false
                if isOpen, next?.isLowercase == true || line.count >= 50 && next?.isLetter == true { continue }
            } else if cut.hasPrefix(".") {
                let word = before.split { !$0.isLetter && !$0.isNumber }.last.map { $0.lowercased() } ?? ""
                if ["mr", "mrs", "ms", "dr", "st", "no", "hr", "fr", "tel"].contains(word) { continue }
                // "Fri. 12 March": a short weekday and its dot.
                if word.count <= 4, Names.weekdayNumber(word) != nil { continue }
            }
            cuts.append(end)
        }
        var units: [Unit] = [], start = 0
        for end in cuts + [source.length] where end > start {
            let range = NSRange(location: start, length: end - start)
            let words = source.substring(with: range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !words.isEmpty { units.append(Unit(range: range, words: words)) }
            start = end
        }
        return units
    }

    // MARK: Times

    /// Every time in a text, such as "9am", "9.30-11.30am", "15:30", "14 Uhr" or "noon".
    static func clocks(in text: String) -> [Hours] {
        struct Found { var hour: Int, minute: Int, isMorning: Bool?, isSure: Bool, isPadded: Bool, range: NSRange }
        let source = text as NSString
        let pattern = "(?<![\\d.:/,£$€])(\\d{1,2})(?:([:.h])(\\d{2})(?!\\d))?(?!\\d|[.,:/]\\d)\\s*(a\\.?m\\b\\.?|p\\.?m\\b\\.?|in the morning|in the afternoon|in the evening|o['’]clock|uhr\\b|h\\b)?|\\b(noon|midday|mittags)\\b"
        let isEvening = !matches("evening|tonight|abend|soir", text).isEmpty
        var found: [Found] = []
        for match in matches(pattern, text) {
            func group(_ number: Int) -> String? { match.range(at: number).location == NSNotFound ? nil : source.substring(with: match.range(at: number)).lowercased() }
            if group(5) != nil { found.append(Found(hour: 12, minute: 0, isMorning: false, isSure: true, isPadded: true, range: match.range)); continue }
            guard let digits = group(1), let hour = Int(digits), hour < 24 else { continue }
            let minute = group(3).flatMap { Int($0) } ?? 0, mark = group(4)
            guard minute < 60 else { continue }
            let isMorning: Bool? = mark.flatMap { $0.hasPrefix("a") || $0.hasSuffix("morning") ? true : $0.hasPrefix("p") || $0.hasPrefix("in") ? false : nil }
            if isMorning != nil, hour > 12 || hour == 0 { if hour == 0 { continue } }
            let before = source.substring(to: match.range.location), after = source.substring(from: NSMaxRange(match.range))
            let isTold = !matches("(?:\\b(?:at|from|to|until|till|by|um|ab|von|bis|à|before|after)|[-–—])\\s*$", before).isEmpty
            let isAlone = !matches("\\bat\\s*$", before).isEmpty && !matches("^\\s*(?:$|[,;!?)\\n]|\\.(?!\\d)|(?:on|until|till|to|for)\\b)", after).isEmpty
            let isSure = mark != nil || group(2) == ":" || group(2) == "h" || group(2) == "." && isTold || isAlone
            found.append(Found(hour: hour, minute: minute, isMorning: isMorning, isSure: isSure, isPadded: digits.hasPrefix("0"), range: match.range))
        }

        func minutes(_ one: Found, _ isMorning: Bool?) -> Int {
            var hour = one.hour
            if hour <= 12, let isMorning {
                hour = hour % 12 + (isMorning ? 0 : 12)
            } else if !one.isPadded, (1 ... 6).contains(hour) || isEvening && (7 ... 8).contains(hour) {
                // No school means 3.30 at night.
                hour += 12
            }
            return hour * 60 + one.minute
        }
        var clocks: [Hours] = [], index = 0
        while index < found.count {
            let one = found[index]
            index += 1
            if index < found.count {
                let next = found[index], end = NSMaxRange(one.range)
                let between = source.substring(with: NSRange(location: end, length: next.range.location - end))
                if next.isSure || one.isSure, !matches("^\\s*(?:\(Names.to))\\s*$", between).isEmpty {
                    let last = minutes(next, next.isMorning)
                    // "9-11am" is in the morning, and "11-1pm" starts before noon.
                    var first = minutes(one, one.isMorning ?? next.isMorning)
                    if one.isMorning == nil, first >= last { first = minutes(one, true) }
                    if first < 1440 { clocks.append(Hours(start: first, end: last > first ? last : nil)) }
                    index += 1
                    continue
                }
            }
            if one.isSure { clocks.append(Hours(start: minutes(one, one.isMorning))) }
        }
        return clocks
    }
}

func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
    // Every pattern here is fixed, and the tests use all of them.
    let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
}

/// The names of months and weekdays, and the words between two dates.
enum Names {
    private static let months: [[String]] = [
        ["january", "januar", "jan", "janvier", "janv", "enero", "gennaio", "januari", "janeiro"],
        ["february", "februar", "feb", "février", "fevrier", "févr", "febrero", "febbraio", "februari", "fevereiro"],
        ["march", "mar", "märz", "maerz", "mars", "marzo", "maart", "março"],
        ["april", "apr", "avril", "abril", "aprile"],
        ["may", "mai", "mayo", "maggio", "mei", "maio"],
        ["june", "jun", "juni", "juin", "junio", "giugno", "junho"],
        ["july", "jul", "juli", "juillet", "julio", "luglio", "julho"],
        ["august", "aug", "août", "aout", "agosto", "augustus"],
        ["september", "sept", "sep", "septembre", "septiembre", "settembre", "setembro"],
        ["october", "oct", "oktober", "okt", "octobre", "octubre", "ottobre", "outubro"],
        ["november", "nov", "novembre", "noviembre", "novembro"],
        ["december", "dec", "dezember", "dez", "décembre", "decembre", "diciembre", "dicembre", "dezembro"],
    ]
    private static let weekdays: [[String]] = [
        ["monday", "mon", "montag", "lundi", "lunes", "lunedì", "maandag"],
        ["tuesday", "tues", "tue", "dienstag", "mardi", "martes", "martedì", "dinsdag"],
        ["wednesday", "weds", "wed", "mittwoch", "mercredi", "miércoles", "mercoledì", "woensdag"],
        ["thursday", "thurs", "thur", "thu", "donnerstag", "jeudi", "jueves", "giovedì", "donderdag"],
        ["friday", "fri", "freitag", "vendredi", "viernes", "venerdì", "vrijdag"],
        ["saturday", "sat", "samstag", "samedi", "sábado", "sabato", "zaterdag"],
        ["sunday", "sun", "sonntag", "dimanche", "domingo", "domenica", "zondag"],
    ]

    private static func any(_ names: [[String]]) -> String { names.flatMap { $0 }.sorted { $0.count > $1.count }.joined(separator: "|") }
    static let month = any(months)
    static let weekday = any(weekdays)
    static let short: Set = ["jan", "janv", "feb", "févr", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "okt", "nov", "dec", "dez"]
    static let to = "-|–|—|to|until|till|through|thru|bis zum|bis|au|al|tot|t/m"
    static let and = ",|and|&|und|et|y|en|or|oder"

    static func monthNumber(_ name: String) -> Int? { months.firstIndex { $0.contains(name.lowercased()) }.map { $0 + 1 } }
    static func weekdayNumber(_ name: String) -> Int? { weekdays.firstIndex { $0.contains(name.lowercased()) } }
}

/// A date before its year is known, and for 3/12 before it is known which one is the month.
private struct Raw {
    var year: Int?
    var month = 0, day = 0
    var until: (year: Int?, month: Int, day: Int)?
    var first = 0, second = 0, lead: Int?
    var weekday: Int?
    var range: NSRange

    mutating func settle(_ isMonthFirst: Bool) {
        guard month == 0 else { return }
        let (day, month) = isMonthFirst ? (second, first) : (first, second)
        guard (1 ... 12).contains(month), Day(2024, month, lead ?? day) != nil, Day(2024, month, day) != nil else { return }
        (self.day, self.month) = (lead ?? day, month)
        if lead != nil { until = (year, month, day) }
    }

    func mention(today: Day, head: Day?) -> Mention? {
        guard let start = resolved(today, head) else { return nil }
        var last: Day?
        if let until {
            let year = until.year ?? start.year
            last = Day(year, until.month, until.day)
            if let end = last, end < start { last = until.year == nil ? Day(year + 1, until.month, until.day) : nil }
        }
        let wrong = weekday.flatMap { $0 == start.weekday ? nil : Day.weekdays[$0] }
        return Mention(day: start, until: last, wrongWeekday: wrong, range: range)
    }

    private func resolved(_ today: Day, _ head: Day?) -> Day? {
        if let year { return Day(year, month, day) }
        if let until, let year = until.year {
            // "29 December to 3 January 2028" starts the year before.
            return Day((until.month, until.day) < (month, day) ? year - 1 : year, month, day)
        }
        let from = head ?? today
        let all = (from.year - 1 ... from.year + 4).compactMap { Day($0, month, day) }
        if let weekday {
            let near = all.filter { $0.weekday == weekday && abs($0.number - from.number) < 400 }
            if let best = near.min(by: { abs($0.number - from.number) < abs($1.number - from.number) }) { return best }
        }
        // A letter that names its own day means days after it. Without that, a letter can have been lying around for a while.
        return all.first { $0.number >= from.number - (head == nil ? 21 : 0) }
    }

    // MARK: Finding them

    private static let ordinal = "(?:st|nd|rd|th|er|\\.|º|°)?"
    private static let named = "(?:\\b(\(Names.weekday)|(?:mo|di|mi|do|fr|sa|so)(?=[.,]))\\b[.,]?\\s*(?:the\\s+|den\\s+|le\\s+|el\\s+)?)?"
    private static let days = "(\\d{1,2}(?!\\d)\(ordinal)(?:\\s*(?:\(Names.to)|\(Names.and))\\s*(?:(?:\(Names.weekday))\\b[.,]?\\s*)?(?:the\\s+)?\\d{1,2}(?!\\d)\(ordinal)){0,6})"
    /// "12 March (Friday)", but not the Friday of "12 March, Friday 13 March".
    private static let after = "(?:\\s*[,(]\\s*(\(Names.weekday))\\b(?![.,]?\\s*(?:the\\s+)?\\d))?"
    private static let isoDate = "(?<!\\d)(\\d{4})-(\\d{1,2})-(\\d{1,2})(?!\\d)"
    private static let dayFirst = "\(named)(?<![\\d.:/£$€])\(days)(?:[ .\\-/]*|[ ]*\\n[ ]*)(?:(?:of|de)\\s+)?(\(Names.month))\\b\\.?(?:,?\\s*(?:(?:de|del)\\s+)?(\\d{4}(?![\\d:])|['’]\\d{2}(?!\\d)))?\(after)"
    private static let monthFirst = "\(named)\\b(\(Names.month))\\b\\.?\\s+(?:the\\s+)?\(days)(?![\\d:]|\\s*(?:am|pm)\\b)(?:,?\\s*(\\d{4})(?![\\d:]))?\(after)"
    private static let digits = "\(named)(?<![\\d.:/£$€])(?:(\\d{1,2})\\.\\s*(?:-|–|bis)\\s*)?(\\d{1,2})([./-])(\\d{1,2})(?:\\4(\\d{4}|\\d{2})(?!\\d))?(?![\\d/])(\\.)?"

    static func all(in text: String) -> [Raw] {
        let source = text as NSString
        var found: [Raw] = []
        func add(_ new: [Raw]) { if let first = new.first, !found.contains(where: { NSIntersectionRange($0.range, first.range).length > 0 }) { found += new } }

        for match in matches(isoDate, text) {
            let parts = (1 ... 3).map { Int(source.substring(with: match.range(at: $0)))! }
            guard Day(parts[0], parts[1], parts[2]) != nil else { continue }
            add([Raw(year: parts[0], month: parts[1], day: parts[2], range: match.range)])
        }
        for (pattern, daysAt, monthAt) in [(dayFirst, 2, 3), (monthFirst, 3, 2)] {
            for match in matches(pattern, text) {
                func group(_ number: Int) -> String? { match.range(at: number).location == NSNotFound ? nil : source.substring(with: match.range(at: number)) }
                guard let list = group(daysAt), let name = group(monthAt), let month = Names.monthNumber(name) else { continue }
                let weekday = (group(1) ?? (list.contains(where: \.isWhitespace) ? nil : group(5))).flatMap(weekday), year = group(4).flatMap { Int($0.filter(\.isNumber)) }.map { $0 < 100 ? $0 + 2000 : $0 }
                // "Year 3 may come along" has no date in it.
                if name == "may", weekday == nil, year == nil, matches("\\d(?:st|nd|rd|th)", list).isEmpty { continue }
                let whole = source.substring(with: match.range)
                if daysAt == 2, whole.contains("\n"), !matches("^\\s+\\d{1,2}(?![\\d:])", source.substring(from: NSMaxRange(match.range))).isEmpty { continue }
                // The dot after "March" ends a sentence. The one after "Mar" doesn't have to.
                var range = match.range
                if whole.hasSuffix("."), daysAt == 2, year == nil, !Names.short.contains(name.lowercased()) { range.length -= 1 }
                let before = source.substring(to: match.range(at: daysAt).location)
                let isClass = !matches("\\b(?:years?|yr|class|classes|grades?|room|ages?|page|klassen?|group|form|no\\.?)\\s*$", before).isEmpty
                add(read(list, month, year, weekday, isClass, range, match.range(at: daysAt)))
            }
        }
        for match in matches(digits, text) {
            func number(_ at: Int) -> Int? { match.range(at: at).location == NSNotFound ? nil : Int(source.substring(with: match.range(at: at))) }
            guard let first = number(3), let second = number(5) else { continue }
            let mark = source.substring(with: match.range(at: 4)), hasWeekday = match.range(at: 1).location != NSNotFound
            let year = number(6).map { $0 < 100 ? $0 + 2000 : $0 }
            if year == nil, !hasWeekday {
                // Without a year, 9-11 is a time, 9.10 often too, and 1/2 can be a half.
                if mark == "-" { continue }
                if mark == ".", match.range(at: 7).location == NSNotFound || !matches("\\b(?:at|from|to|until|um|ab|by)\\s*$", source.substring(to: match.range(at: 3).location)).isEmpty { continue }
                if mark == "/", first == 24 && second == 7 || !matches("^\\s*(?:day|price|term|hour)", source.substring(from: NSMaxRange(match.range))).isEmpty { continue }
            }
            var one = Raw(year: year, first: first, second: second, lead: number(2), range: match.range)
            one.weekday = hasWeekday ? weekday(source.substring(with: match.range(at: 1))) : nil
            // With dots the day always comes first.
            if mark == "." { one.settle(false); if one.month == 0 { continue } }
            if year != nil || mark != ".", source.substring(with: match.range).hasSuffix(".") { one.range.length -= 1 }
            add([one])
        }
        return found.sorted { ($0.range.location, $0.day) < ($1.range.location, $1.day) }
    }

    private static func weekday(_ name: String) -> Int? {
        Names.weekdayNumber(name) ?? ["mo", "di", "mi", "do", "fr", "sa", "so"].firstIndex(of: name.lowercased())
    }

    /// Takes "3, 4 and 5", "12-14" or "12" apart.
    private static func read(_ list: String, _ month: Int, _ year: Int?, _ named: Int?, _ isClass: Bool, _ range: NSRange, _ place: NSRange) -> [Raw] {
        let source = list as NSString
        let parts = matches("(\(Names.to)|\(Names.and))?\\s*(?:(\(Names.weekday))\\b[.,]?\\s*)?(?:the\\s+)?(\\d{1,2})\(ordinal)", list)
        var days: [Raw] = [], isList = false
        for match in parts {
            func group(_ number: Int) -> String? { match.range(at: number).location == NSNotFound ? nil : source.substring(with: match.range(at: number)) }
            let day = Int(group(3)!)!
            guard Day(2024, month, day) != nil else { continue }
            let weekday = group(2).flatMap(weekday)
            if let word = group(1)?.lowercased(), !matches("^(?:\(Names.to))$", word).isEmpty, let last = days.indices.last, days[last].day < day {
                days[last].until = (year, month, day)
            } else {
                if let word = group(1), word != "," { isList = true }
                // Each has its own place, so that the same words aren't two dates at once.
                let own = parts.count == 1 ? range : NSRange(location: place.location + match.range(at: 3).location, length: match.range(at: 3).length)
                days.append(Raw(year: year, month: month, day: day, weekday: weekday, range: own))
            }
        }
        // "Year 3, 12 March" and "Years 5 and 6, 12 March" name one day.
        let isRising = zip(days, days.dropFirst()).allSatisfy { $0.day < $1.day }
        if days.count > 1, isClass || !isList || !isRising { days = [days[days.count - 1]] }
        else if isClass, days.count == 1, parts.count == 1 { return [] }
        guard !days.isEmpty else { return [] }
        if days[0].weekday == nil { days[0].weekday = named }
        if days.count == 1 { days[0].range = range } else {
            // The last one also covers the month, so that it isn't taken for anything else.
            let last = days.count - 1, start = days[last].range.location
            if NSMaxRange(range) > start { days[last].range.length = NSMaxRange(range) - start }
            days[0].range = NSRange(location: range.location, length: max(1, NSMaxRange(days[0].range) - range.location))
        }
        return days
    }
}
