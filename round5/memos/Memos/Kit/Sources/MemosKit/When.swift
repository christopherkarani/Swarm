import Foundation

/// A day, with or without a time, as on a wall calendar.
public struct Due: Equatable, Sendable {
    public var year: Int, month: Int, day: Int
    public var hour: Int?, minute: Int?

    private static let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    public init(year: Int, month: Int, day: Int, hour: Int? = nil, minute: Int? = nil) {
        (self.year, self.month, self.day, self.hour, self.minute) = (year, month, day, hour, minute)
    }

    init(_ date: Date, in zone: TimeZone, withTime: Bool = true) {
        let parts = Self.calendar(zone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!, hour: withTime ? parts.hour : nil, minute: withTime ? parts.minute : nil)
    }

    /// Such as "Sun 3 Jan 2027, 09:00".
    public var text: String {
        let calendar = Self.calendar(.gmt)
        let weekday = calendar.component(.weekday, from: calendar.date(from: DateComponents(year: year, month: month, day: day))!)
        let date = "\(Self.days[weekday - 1]) \(day) \(Self.months[month - 1]) \(year)"
        guard let hour, let minute else { return date }
        return "\(date), \(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }

    /// Reads what `text` wrote.
    public init?(_ text: String) {
        let parts = text.split { " ,:".contains($0) }.map(String.init)
        guard parts.count == 4 || parts.count == 6, let day = Int(parts[1]), let month = Self.months.firstIndex(of: parts[2]), let year = Int(parts[3]) else { return nil }
        self.init(year: year, month: month + 1, day: day)
        guard parts.count == 6 else { return }
        guard let hour = Int(parts[4]), let minute = Int(parts[5]) else { return nil }
        (self.hour, self.minute) = (hour, minute)
    }

    /// For Reminders. It has no time zone: nine is nine wherever the person is.
    public var components: DateComponents {
        DateComponents(calendar: Self.calendar(.current), year: year, month: month, day: day, hour: hour, minute: minute)
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

/// Reads spoken English days and times, such as "tomorrow at half past nine". Code does this, as small models can't count days.
enum When {
    /// - Returns: The day and time, or nil if there is none in it. `isWhole` is false when some words weren't understood.
    static func read(_ text: String, from start: Date, in zone: TimeZone) -> (due: Due?, isWhole: Bool) {
        var reader = Reader(words: tokens(text), start: start, calendar: Due.calendar(zone))
        reader.read()
        return (reader.due(), reader.isWhole)
    }

    static let fillers: Set<String> = ["at", "on", "the", "by", "this", "of", "in", "around", "about", "before", "until", "till", "sharp", "latest", "for", "and", "then", "a", "an", "from", "now", "oclock", "day"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]

    /// Lowercase words, with numbers as digits: "Twenty-fifth, nine a.m." is 25th, 9, am.
    static func tokens(_ text: String) -> [String] {
        var plain = text.lowercased().replacingOccurrences(of: "’", with: "'")
        for (from, to) in [("a.m", "am"), ("p.m", "pm"), ("o'clock", "oclock"), ("'s", "")] { plain = plain.replacingOccurrences(of: from, with: to) }
        var raw: [String] = [], word = ""
        func close() { if !word.isEmpty { raw.append(word) }; word = "" }
        let letters = Array(plain)
        for (index, letter) in letters.enumerated() {
            let isBetweenDigits = index > 0 && index + 1 < letters.count && letters[index - 1].isNumber && letters[index + 1].isNumber
            if letter == ":" || letter == ".", isBetweenDigits { word.append(":"); continue }
            guard letter.isLetter || letter.isNumber else { close(); continue }
            // "9am" is two words, and "5th" is one.
            if letter.isLetter, word.last?.isNumber == true {
                let end = String(letters[index...].prefix { $0.isLetter })
                if !["st", "nd", "rd", "th"].contains(end) { close() } else if end.first == letter { word += "th"; continue }
            } else if letter.isLetter, word.hasSuffix("th"), word.first?.isNumber == true { continue }
            word.append(letter)
        }
        close()

        var found: [String] = [], index = 0
        while index < raw.count {
            let word = raw[index], next = index + 1 < raw.count ? raw[index + 1] : ""
            index += 1
            if let ten = tens[word] {
                if let one = small.firstIndex(of: next), 1 ... 9 ~= one { found.append("\(ten + one)"); index += 1 }
                else if let one = ordinals.firstIndex(of: next), one < 9 { found.append("\(ten + one + 1)th"); index += 1 }
                else { found.append("\(ten)") }
            } else if let number = small.firstIndex(of: word) { found.append("\(number)") }
            else if let number = ordinals.firstIndex(of: word) { found.append("\(number + 1)th") }
            else if word == "thirtieth" { found.append("30th") }
            else if word == "couple" { found.append("2") }
            else { found.append(word) }
        }
        return found
    }

    private struct Reader {
        enum Part { case morning, afternoon, evening, night }

        let words: [String]
        let start: Date
        let calendar: Calendar
        var index = 0
        var isWhole = true
        var day: Date?
        var isToday = false
        var clock: (hour: Int, minute: Int)?
        /// Whether am, pm or a 24-hour time left no doubt.
        var isSure = false
        var part: Part?
        var exact: Date?

        init(words: [String], start: Date, calendar: Calendar) {
            (self.words, self.start, self.calendar) = (words, start, calendar)
        }

        var today: Date { calendar.startOfDay(for: start) }
        func word(_ ahead: Int = 0) -> String { words.indices.contains(index + ahead) ? words[index + ahead] : "" }
        func number(_ ahead: Int = 0) -> Int? { Int(word(ahead)) }
        func ordinal(_ ahead: Int = 0) -> Int? { word(ahead).hasSuffix("th") ? Int(word(ahead).dropLast(2)) : nil }
        func after(_ count: Int, _ unit: Calendar.Component, from date: Date? = nil) -> Date { calendar.date(byAdding: unit, value: count, to: date ?? today)! }

        mutating func read() {
            while index < words.count {
                if day == nil, exact == nil, let used = takeDay() { index += used; continue }
                if clock == nil, exact == nil, let used = takeClock() { index += used; continue }
                if part == nil, let used = takePart() { index += used; continue }
                if !When.fillers.contains(word()) { isWhole = false }
                index += 1
            }
        }

        // MARK: Days

        mutating func takeDay() -> Int? {
            if word() == "today" { day = today; isToday = true; return 1 }
            if word() == "tonight" { day = today; isToday = true; part = .night; return 1 }
            if word() == "tomorrow" { day = after(1, .day); return 1 }
            if word() == "day", word(1) == "after", word(2) == "tomorrow" { day = after(2, .day); return 3 }
            if let used = takeDistance() { return used }
            if let used = takeWeekday() { return used }
            return takeDate()
        }

        /// "in two hours", "3 days from now", "in half an hour", "in a week".
        mutating func takeDistance() -> Int? {
            var at = 0
            let hasIn = word() == "in"
            if hasIn { at += 1 }
            if hasIn, word(at) == "half", word(at + 1) == "an", word(at + 2) == "hour" { exact = start.addingTimeInterval(1800); return at + 3 }
            var count: Int?
            if word(at) == "a" || word(at) == "an" { count = 1; at += 1 }
            if let number = number(at) { count = number; at += 1; if word(at) == "of" { at += 1 } }
            guard let count, count < 1000 else { return nil }
            let unit = word(at).hasSuffix("s") ? String(word(at).dropLast()) : word(at)
            guard ["minute", "hour", "day", "week", "month"].contains(unit) else { return nil }
            at += 1
            if word(at) == "from", word(at + 1) == "now" { at += 2 } else if !hasIn { return nil }
            // "In an hour and a half" isn't an hour.
            switch unit {
            case "minute": exact = start.addingTimeInterval(Double(count) * 60)
            case "hour": exact = start.addingTimeInterval(Double(count) * 3600)
            case "day": day = after(count, .day)
            case "week": day = after(count * 7, .day)
            default: day = after(count, .month)
            }
            return at
        }

        mutating func takeWeekday() -> Int? {
            let now = calendar.component(.weekday, from: start) - 1
            /// A day of the week after this one. Weeks begin on Monday.
            func nextWeek(_ weekday: Int) -> Date { after(7 - (now + 6) % 7 + (weekday + 6) % 7, .day) }
            if word() == "next" {
                if word(1) == "week" {
                    let at = word(2) == "on" ? 3 : 2
                    if let weekday = weekdays.firstIndex(of: word(at)) { day = nextWeek(weekday); return at + 1 }
                    day = nextWeek(1)
                    return 2
                }
                guard let weekday = weekdays.firstIndex(of: word(1)) else { return nil }
                day = nextWeek(weekday)
                return 2
            }
            if word() == "weekend" { day = after(now == 0 || now == 6 ? 0 : 6 - now, .day); isToday = day == today; return 1 }
            let isThis = word() == "this"
            guard let weekday = weekdays.firstIndex(of: word(isThis ? 1 : 0)) else { return nil }
            let used = isThis ? 2 : 1
            if word(used) == "next", word(used + 1) == "week" { day = nextWeek(weekday); return used + 2 }
            let ahead = (weekday - now + 7) % 7
            day = after(ahead == 0 && !isThis ? 7 : ahead, .day)
            isToday = day == today
            return used
        }

        /// "5 January", "the 5th of January 2027", "January 5th", "the 5th".
        mutating func takeDate() -> Int? {
            var number: Int?, month: Int?, used = 0
            if let first = months.firstIndex(of: word()) {
                // "May" alone is a word like any other.
                guard let date = ordinal(1) ?? self.number(1) else { return nil }
                (number, month, used) = (date, first + 1, 2)
            } else if let date = ordinal() ?? self.number() {
                let at = word(1) == "of" ? 2 : 1
                if let named = months.firstIndex(of: word(at)) { (number, month, used) = (date, named + 1, at + 1) }
                else if ordinal() != nil { (number, used) = (date, 1) }
            }
            guard let number, 1 ... 31 ~= number else { return nil }
            func make(_ year: Int, _ month: Int) -> Date? {
                let parts = DateComponents(year: year, month: month, day: number)
                guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == number else { return nil }
                return date
            }
            let now = calendar.dateComponents([.year, .month], from: start)
            var candidates: [Date?] = []
            if let month {
                if let year = self.number(used), 2000 ... 2100 ~= year {
                    guard let date = make(year, month) else { return nil }
                    day = date
                    isToday = day == today
                    return used + 1
                }
                // The 29th of February can be years away.
                candidates = (0 ... 8).map { make(now.year! + $0, month) }
            } else {
                candidates = (0 ... 3).map { make(now.year! + (now.month! - 1 + $0) / 12, (now.month! - 1 + $0) % 12 + 1) }
            }
            guard let next = candidates.compactMap(\.self).first(where: { $0 >= today }) else { return nil }
            day = next
            isToday = day == today
            return used
        }

        // MARK: Times

        mutating func takeClock() -> Int? {
            if word() == "noon" || word() == "midday" { clock = (12, 0); isSure = true; return 1 }
            if word() == "midnight" { clock = (23, 59); isSure = true; return 1 }
            let minutes: Int? = word() == "half" ? 30 : word() == "quarter" ? 15 : number()
            let way = word(1) == "past" || word(1) == "after" ? 1 : word(1) == "to" ? -1 : 0
            if way != 0, let minutes, minutes % 5 == 0, 1 ..< 60 ~= minutes, let hour = number(2), 1 ... 12 ~= hour {
                let all = (hour * 60 + way * minutes + 1440) % 1440
                // "Quarter to one" is 12:45, and not 0:45.
                clock = (all / 60 == 0 ? 12 : all / 60, all % 60)
                return 3 + takeHalf(3)
            }
            let parts = word().split(separator: ":").compactMap { Int($0) }
            if parts.count == 2, 0 ... 23 ~= parts[0], 0 ... 59 ~= parts[1] {
                clock = (parts[0], parts[1])
                isSure = word().hasPrefix("0") || parts[0] > 12
                return 1 + takeHalf(1)
            }
            guard let hour = number(), 0 ... 23 ~= hour else { return nil }
            clock = (hour, 0)
            isSure = hour == 0 || hour > 12
            var used = 1
            if let minute = number(1), 10 ... 59 ~= minute { clock!.minute = minute; used = 2 }
            if word(used) == "oclock" { used += 1 }
            return used + takeHalf(used)
        }

        /// "am" or "pm".
        mutating func takeHalf(_ ahead: Int) -> Int {
            guard word(ahead) == "am" || word(ahead) == "pm", clock!.hour <= 12 else { return 0 }
            clock!.hour = clock!.hour % 12 + (word(ahead) == "pm" ? 12 : 0)
            isSure = true
            return 1
        }

        mutating func takePart() -> Int? {
            switch word() {
            case "morning": part = .morning
            case "afternoon": part = .afternoon
            case "evening": part = .evening
            case "night": part = .night
            default: return nil
            }
            return 1
        }

        // MARK: Together

        func due() -> Due? {
            if let exact { return Due(exact, in: calendar.timeZone) }
            guard day != nil || clock != nil || part != nil else { return nil }
            var date = day ?? today
            guard let clock else {
                var due = Due(date, in: calendar.timeZone, withTime: false)
                let usual: Int? = switch part { case .morning: 9; case .afternoon: 15; case .evening: 18; case .night: 20; case nil: nil }
                if let usual {
                    // "In the morning", said in the evening.
                    if day == nil, let time = calendar.date(bySettingHour: usual, minute: 0, second: 0, of: date), time <= start, part == .morning {
                        due = Due(after(1, .day), in: calendar.timeZone, withTime: false)
                    }
                    (due.hour, due.minute) = (usual, 0)
                }
                return due
            }
            var hour = clock.hour
            let minute = clock.minute
            func isPast(_ hour: Int) -> Bool { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: today)! <= start }
            if !isSure {
                switch part {
                case .morning: hour %= 12
                case .night where hour == 12 || hour < 5:
                    // "Tonight at one" is after midnight.
                    hour %= 12
                    date = after(1, .day, from: date)
                case .afternoon, .evening, .night: hour = hour % 12 + 12
                case nil:
                    // Nobody means three at night. Nine is in the morning, unless that is over today.
                    if 1 ... 6 ~= hour { hour += 12 }
                    if day == nil || isToday, hour < 12, isPast(hour), !isPast(hour + 12) { hour += 12 }
                }
            }
            if day == nil, date == today, isPast(hour) { date = after(1, .day); if !isSure, part == nil, hour > 18 { hour -= 12 } }
            var due = Due(date, in: calendar.timeZone, withTime: false)
            (due.hour, due.minute) = (hour, minute)
            return due
        }
    }
}
