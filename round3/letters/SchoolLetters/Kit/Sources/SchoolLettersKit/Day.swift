/// One day on the calendar, without a time zone.
public struct Day: Sendable, Hashable, Comparable {
    public let year: Int, month: Int, day: Int

    /// Nil for a day that doesn't exist, such as 30 February.
    public init?(_ year: Int, _ month: Int, _ day: Int) {
        guard (1 ... 12).contains(month), day >= 1, day <= Day.length(year, month) else { return nil }
        (self.year, self.month, self.day) = (year, month, day)
    }

    private static func length(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days since 1 January 1970.
    public var number: Int {
        let y = month <= 2 ? year - 1 : year, century = (y >= 0 ? y : y - 399) / 400, ofCentury = y - century * 400
        let ofYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return century * 146_097 + ofCentury * 365 + ofCentury / 4 - ofCentury / 100 + ofYear - 719_468
    }

    /// 0 is Monday.
    public var weekday: Int { (((number + 3) % 7) + 7) % 7 }

    public static func < (a: Day, b: Day) -> Bool { a.number < b.number }

    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// Such as "Friday 12 March 2027": a day that nobody can read as another one.
    public var written: String { "\(Day.weekdays[weekday]) \(day) \(Day.months[month - 1]) \(year)" }

    /// Reads what ``written`` gives.
    public init?(written: String) {
        let parts = written.split(separator: " ")
        guard parts.count == 4, let day = Int(parts[1]), let month = Day.months.firstIndex(of: String(parts[2])), let year = Int(parts[3]) else { return nil }
        self.init(year, month + 1, day)
    }
}

/// A time on a day, in minutes after midnight, and when it ends if that is known.
public struct Hours: Sendable, Hashable {
    public var start: Int
    public var end: Int?

    public init(start: Int, end: Int? = nil) { (self.start, self.end) = (start, end) }

    private static func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
    private static func words(_ minutes: Int) -> String { "\(two(minutes / 60)):\(two(minutes % 60))" }

    /// Such as "09:00" or "09:00 to 15:30".
    public var written: String { Hours.words(start) + (end.map { " to \(Hours.words($0))" } ?? "") }

    /// Reads what ``written`` gives.
    public init?(written: String) {
        func minutes(_ text: Substring) -> Int? {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 && (0 ..< 24).contains(parts[0]) && (0 ..< 60).contains(parts[1]) ? parts[0] * 60 + parts[1] : nil
        }
        let parts = written.split(separator: " ")
        guard let first = parts.first, let start = minutes(first) else { return nil }
        self.init(start: start, end: parts.count == 3 ? minutes(parts[2]) : nil)
    }
}
