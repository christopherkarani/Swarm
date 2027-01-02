import Foundation

/// Works out a day and a time from the words that were said, counted from when the memo was recorded. Knows English.
///
/// When the words could mean two days, it gives none: the words themselves are always shown, so nothing is lost or made up.
enum Due {
    private enum Found<Thing: Equatable> {
        case none, unclear
        case one(Thing)
    }

    private struct Time: Equatable {
        var hour: Int, minute: Int
        /// Whether morning or afternoon is known.
        var isSure: Bool
    }

    private struct Reading {
        var day = Found<Date>.none
        var time = Found<Time>.none
        /// "In two hours".
        var moment: Date?
        var isEmpty: Bool {
            if moment == nil, case .none = day, case .none = time { true } else { false }
        }
    }

    /// - Parameters:
    ///   - when: The words the model picked for the day and time.
    ///   - sentence: The sentence around them. It fills in what the model left out, if it can only mean one thing.
    static func find(when: String?, sentence: String?, memo: Memo) -> (due: String?, said: String?) {
        let calendar = calendar(memo.zone)
        let first = when.map { read($0, memo.recordedAt, calendar) } ?? Reading()
        let around = sentence.map { read($0, memo.recordedAt, calendar) } ?? Reading()
        var all = first, said = when
        if all.isEmpty, !around.isEmpty {
            (all, said) = (around, sentence)
        } else if all.moment == nil {
            if case .none = all.day {
                all.day = around.day
                if case .none = around.day {} else { said = sentence }
            }
            if case .none = all.time, case .one = around.time, same(all.day, around.day) {
                all.time = around.time
                said = sentence
            }
        }
        return (text(all, memo.recordedAt, calendar), said?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func same(_ one: Found<Date>, _ other: Found<Date>) -> Bool {
        if case .one(let a) = one, case .one(let b) = other { a == b } else { false }
    }

    private static func text(_ reading: Reading, _ recorded: Date, _ calendar: Calendar) -> String? {
        if let moment = reading.moment { return words(for: moment, zone: calendar.timeZone.identifier) }
        let today = calendar.startOfDay(for: recorded)
        var day: Date?
        switch reading.day {
        case .unclear: return nil
        case .one(let date): day = date
        case .none: break
        }
        guard case .one(let time) = reading.time else { return day.map { dayText($0, calendar) } }
        func at(_ day: Date, _ hour: Int) -> Date? {
            // Midnight belongs to the evening before it.
            guard let date = calendar.date(byAdding: .day, value: hour / 24, to: day) else { return nil }
            return calendar.date(bySettingHour: hour % 24, minute: time.minute, second: 0, of: date)
        }
        let usual = time.isSure || !(1 ... 6).contains(time.hour) ? time.hour : time.hour + 12
        var choices: [Date] = []
        if day == nil || day == today {
            // "At eight", said at ten in the morning, is this evening.
            let hours = time.isSure ? [time.hour] : [time.hour, time.hour + 12].filter { (7 ... 23).contains($0) }
            choices = hours.compactMap { at(today, $0) }.filter { $0 > recorded }
        }
        let other = day ?? calendar.date(byAdding: .day, value: 1, to: today)
        return (choices.first ?? other.flatMap { at($0, usual) }).map { words(for: $0, zone: calendar.timeZone.identifier) }
    }

    // MARK: Reading

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let shortDays = ["mon": 1, "tue": 2, "tues": 2, "wed": 3, "thu": 4, "thur": 4, "thurs": 4, "fri": 5]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let shortMonths = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12]

    private static func weekday(_ word: String) -> Int? { weekdays.firstIndex(of: word) ?? shortDays[word] }
    private static func month(_ word: String) -> Int? { months.firstIndex(of: word).map { $0 + 1 } ?? shortMonths[word] }
    private static func ordinal(_ word: String) -> Int? {
        guard ["st", "nd", "rd", "th"].contains(String(word.suffix(2))), let number = Int(word.dropLast(2)), (1 ... 31).contains(number) else { return nil }
        return number
    }

    private static func read(_ text: String, _ recorded: Date, _ calendar: Calendar) -> Reading {
        let words = Spoken.tokens(text)
        var reading = Reading(time: times(words))
        let today = calendar.startOfDay(for: recorded)
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        func after(_ count: Int, _ unit: Calendar.Component = .day) -> Date? { calendar.date(byAdding: unit, value: count, to: today) }

        var days: [Date] = [], named: [(day: Int, isNext: Bool, isThis: Bool)] = []
        var isVague = false, hasDate = false
        func add(_ date: Date?) { if let date { days.append(date) } else { isVague = true } }
        let nextWeek = words.indices.contains { word($0) == "next" && word($0 + 1) == "week" }

        for index in words.indices {
            let now = words[index], next = word(index + 1), before = word(index - 1)
            if now == "tomorrow" {
                if before == "after", word(index - 2) == "day" { add(after(2)) } else if before == "from" { isVague = true } else { add(after(1)) }
            } else if now == "today" || now == "tonight" {
                if before == "from" { isVague = true } else { add(today) }
            } else if now == "this", ["morning", "afternoon", "evening"].contains(next) {
                add(today)
            } else if now == "day", next == "before" || next == "after" && word(index + 2) != "tomorrow" {
                isVague = true
            } else if now == "weekend" || now == "next" && ["month", "year"].contains(next) && !(before == "of") {
                isVague = true
            } else if now == "next", next == "week", !words.contains(where: { weekday($0) != nil }) {
                isVague = true
            } else if now == "end", next == "of" {
                let rest = words[(index + 2)...].prefix(2)
                if rest.last == "month", rest.first != "next", let interval = calendar.dateInterval(of: .month, for: today) {
                    add(calendar.date(byAdding: .day, value: -1, to: interval.end))
                } else if rest.last != "day" {
                    isVague = true
                }
            } else if let day = weekday(now) {
                if next == "week" || next == "after" && word(index + 2) == "next" || ["last", "from", "until", "since"].contains(before) && before != "until" {
                    isVague = true
                } else {
                    named.append((day, before == "next" || nextWeek, before == "this"))
                }
            } else if let number = month(now) {
                // "January 5th", "5 January", "the 5th of January".
                var day: Int?, end = index + 1
                let later = word(index + 1) == "the" ? index + 2 : index + 1
                if let found = ordinal(before) ?? Int(before) { day = found }
                else if before == "of", let found = ordinal(word(index - 2)) { day = found }
                else if let found = ordinal(word(later)) ?? Int(word(later)), (1 ... 31).contains(found) { day = found; end = later + 1 }
                guard let day else {
                    // "May" and "march" are ordinary words too.
                    if !["may", "march", "mar"].contains(now) { isVague = true }
                    continue
                }
                hasDate = true
                add(date(day, number, Int(word(end)).flatMap { (2000 ... 2100).contains($0) ? $0 : nil }, today, calendar))
            } else if let day = ordinal(now), ["the", "on"].contains(before), month(next) == nil, month(before) == nil, !(before == "the" && month(word(index - 2)) != nil) {
                // "The 5th". In "the first thing" and "the second car" it isn't a day.
                let ofWhat = word(index + 2)
                if next == "of", month(ofWhat) != nil { continue }
                if next == "of", ofWhat == "next", word(index + 3) == "month" {
                    hasDate = true
                    let start = calendar.dateInterval(of: .month, for: today)?.end
                    add(start.flatMap { exact(day, in: $0, calendar) })
                } else if next.isEmpty || ["at", "in", "by", "before", "and", "around", "i", "we"].contains(next) || next == "of" && ["the", "this"].contains(ofWhat) && word(index + 3) == "month" {
                    hasDate = true
                    add(comingDay(day, today, calendar))
                }
            }
            // "In two weeks", "two weeks from now".
            if ["minute", "minutes", "hour", "hours", "day", "days", "week", "weeks", "month", "months"].contains(now) {
                var count: Int?, start = index - 1
                if let number = Int(before) { count = number }
                else if before == "a" || before == "an" {
                    count = 1
                    if now == "hour", word(index - 2) == "half" { count = 0; start = index - 2 }
                } else if before == "couple" || before == "of" && word(index - 2) == "couple" {
                    count = 2
                    start = before == "of" ? index - 3 : index - 2
                }
                let isIn = ["in", "within"].contains(word(start - 1)) && !(["morning", "afternoon", "evening"].contains(next))
                let isFromNow = next == "from" && ["now", "today"].contains(word(index + 2))
                if next == "from", !isFromNow { isVague = true }
                guard let count, isIn || isFromNow else { continue }
                switch now.first {
                case "h": reading.moment = calendar.date(byAdding: .minute, value: count == 0 ? 30 : count * 60, to: recorded)
                case "d": add(after(count))
                case "w": add(after(count * 7))
                case _ where now.hasPrefix("minute"): reading.moment = calendar.date(byAdding: .minute, value: count, to: recorded)
                default: add(after(count, .month))
                }
            }
        }

        let current = calendar.component(.weekday, from: today) - 1
        if hasDate, !named.isEmpty {
            // "Friday the 15th": the date decides, if it is a Friday.
            if !named.allSatisfy({ one in days.contains { calendar.component(.weekday, from: $0) - 1 == one.day } }) { isVague = true }
        } else {
            for one in named {
                let ahead = (one.day - current + 7) % 7
                if one.isNext {
                    // Weeks start on Monday here: "next Friday" is the Friday of next week.
                    add(after(7 - (current + 6) % 7 + (one.day + 6) % 7))
                } else {
                    add(after(ahead == 0 && !one.isThis && !days.contains(today) ? 7 : ahead))
                }
            }
        }
        let different = Set(days)
        if isVague || different.count > 1 { reading.day = .unclear } else if let day = different.first { reading.day = .one(day) }
        return reading
    }

    private static func exact(_ day: Int, in month: Date, _ calendar: Calendar) -> Date? {
        guard let days = calendar.range(of: .day, in: .month, for: month), days.contains(day) else { return nil }
        var parts = calendar.dateComponents([.year, .month], from: month)
        parts.day = day
        return calendar.date(from: parts)
    }

    private static func date(_ day: Int, _ month: Int, _ year: Int?, _ today: Date, _ calendar: Calendar) -> Date? {
        let this = calendar.component(.year, from: today)
        // Eight years ahead there has been a 29 February.
        for year in year.map({ [$0] }) ?? Array(this ... this + 8) {
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)), let date = exact(day, in: start, calendar) else { continue }
            if date >= today { return date }
        }
        return nil
    }

    private static func comingDay(_ day: Int, _ today: Date, _ calendar: Calendar) -> Date? {
        guard var month = calendar.dateInterval(of: .month, for: today)?.start else { return nil }
        for _ in 0 ..< 3 {
            if let date = exact(day, in: month, calendar), date >= today { return date }
            guard let next = calendar.date(byAdding: .month, value: 1, to: month) else { return nil }
            month = next
        }
        return nil
    }

    private static func times(_ words: [String]) -> Found<Time> {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        let isNight = words.contains { ["tonight", "night"].contains($0) }
        var part: String?
        if words.contains("morning") { part = "am" }
        if isNight || words.contains(where: { ["afternoon", "evening"].contains($0) }) { part = part == nil ? "pm" : nil }

        var found: [Time] = []
        func add(_ hour: Int, _ minute: Int, _ half: String?) {
            guard (0 ... 23).contains(hour), (0 ... 59).contains(minute) else { return }
            let half = half ?? part
            if hour == 0 || hour > 12 { found.append(Time(hour: hour, minute: minute, isSure: true)) }
            else if half == "am" { found.append(Time(hour: hour % 12, minute: minute, isSure: true)) }
            else if half == "pm" { found.append(Time(hour: hour == 12 && isNight ? 24 : hour % 12 + 12, minute: minute, isSure: true)) }
            else { found.append(Time(hour: hour, minute: minute, isSure: false)) }
        }
        func half(_ index: Int) -> String? { ["am", "pm"].contains(word(index)) ? word(index) : nil }
        /// The hour before "to five" is four.
        func to(_ hour: Int, _ minutes: Int, _ half: String?) { add(hour == 1 ? 12 : hour - 1, 60 - minutes, half) }

        let leads: Set<String> = ["at", "by", "before", "around", "about", "until", "till", "after", "from", "between"]
        let notHours: Set<String> = ["minute", "minutes", "hour", "hours", "day", "days", "week", "weeks", "month", "months", "percent", "of", "people", "euros", "dollars", "pounds", "times"]
        var index = 0
        while index < words.count {
            let now = words[index], next = word(index + 1)
            let hour = Int(now)
            defer { index += 1 }
            if now == "noon" || now == "midday" { found.append(Time(hour: 12, minute: 0, isSure: true)); continue }
            if now == "midnight" { found.append(Time(hour: 24, minute: 0, isSure: true)); continue }
            if now.contains(":") {
                let parts = now.split(separator: ":").compactMap { Int($0) }
                if parts.count == 2, now.split(separator: ":")[1].count == 2 { add(parts[0], parts[1], half(index + 1)) }
                continue
            }
            let minutes = now == "half" ? 30 : now == "quarter" ? 15 : hour.flatMap { (1 ... 29).contains($0) ? $0 : nil }
            if let minutes {
                let link = next == "minutes" ? index + 2 : index + 1
                if let hour = Int(word(link + 1)), (1 ... 12).contains(hour) {
                    if word(link) == "past" { add(hour, minutes, half(link + 2)); index = link + 1; continue }
                    // "From 5 to 7" isn't five minutes to seven.
                    if word(link) == "to", word(index - 1) != "from", now == "quarter" || minutes % 5 == 0 { to(hour, minutes, half(link + 2)); index = link + 1; continue }
                }
            }
            guard let hour, (0 ... 23).contains(hour) else { continue }
            if let half = half(index + 1) { add(hour, 0, half); continue }
            if next == "oclock" { add(hour, 0, half(index + 2)); index += 1; continue }
            let isLed = leads.contains(word(index - 1))
            if let minute = Int(next), (10 ... 59).contains(minute), isLed || half(index + 2) != nil {
                add(hour, minute, half(index + 2))
                index += 1
                continue
            }
            let part = word(index + 3)
            let hasPart = next == "in" && word(index + 2) == "the" && ["morning", "afternoon", "evening"].contains(part) || next == "at" && word(index + 2) == "night"
            if hasPart || isLed && !notHours.contains(next) && month(next) == nil { add(hour, 0, nil) }
        }
        // "From three to five" starts at three.
        if words.contains("from") || words.contains("between"), let first = found.first { return .one(first) }
        var different: [Time] = []
        for time in found where !different.contains(time) { different.append(time) }
        return different.count > 1 ? .unclear : different.first.map { .one($0) } ?? .none
    }

    // MARK: As text

    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        return calendar
    }

    private static func dayText(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.weekday, .day, .month, .year], from: date)
        return "\(weekdays[parts.weekday! - 1].capitalized) \(parts.day!) \(months[parts.month! - 1].capitalized) \(parts.year!)"
    }

    /// Such as "Friday 8 January 2027 at 15:00".
    static func words(for date: Date, zone: String) -> String {
        let calendar = calendar(zone), time = calendar.dateComponents([.hour, .minute], from: date)
        func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
        return "\(dayText(date, calendar)) at \(two(time.hour!)):\(two(time.minute!))"
    }

    fileprivate static func parts(of text: String) -> DateComponents? {
        let words = text.split(separator: " ").map(String.init)
        guard words.count == 4 || words.count == 6, let day = Int(words[1]), let month = month(words[2].lowercased()), let year = Int(words[3]) else { return nil }
        var parts = DateComponents(year: year, month: month, day: day)
        if words.count == 6 {
            let time = words[5].split(separator: ":").compactMap { Int($0) }
            guard time.count == 2 else { return nil }
            (parts.hour, parts.minute) = (time[0], time[1])
        }
        return parts
    }
}

extension NewTask {
    /// The day, and the time if one was said, for a calendar. Nil without a day.
    public var dueParts: DateComponents? { due.flatMap(Due.parts) }
}
