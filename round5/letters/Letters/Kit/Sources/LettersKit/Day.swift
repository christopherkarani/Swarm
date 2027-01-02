import Foundation
import Swarm

/// One day, with no clock and no time zone in it, so that it can't slip to the day before.
@Generable public struct Day: Comparable {
    public var year: Int
    public var month: Int
    public var day: Int

    public static func < (a: Day, b: Day) -> Bool { a.number < b.number }
}

extension Day {
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    /// Nil for a day that doesn't exist, such as 31 February.
    init?(_ year: Int, _ month: Int, _ day: Int) {
        guard (1 ... 12).contains(month), day >= 1, day <= Day.length(year, month) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    private static func length(_ year: Int, _ month: Int) -> Int {
        if month == 2 { return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28 }
        return [4, 6, 9, 11].contains(month) ? 30 : 31
    }

    /// Days since 1 March of the year 0.
    var number: Int {
        let y = month > 2 ? year : year - 1, m = (month + 9) % 12
        return 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + day - 1
    }

    /// 0 is Monday.
    var weekday: Int { (number + 2) % 7 }
    var next: Day { Day(year, month, day + 1) ?? Day(year, month + 1, 1) ?? Day(year: year + 1, month: 1, day: 1) }

    /// Such as "Friday 5 February 2027".
    public var long: String { "\(Day.weekdays[weekday]) \(day) \(Day.months[month - 1]) \(year)" }

    /// Reads what `long` wrote.
    public init?(long: String) {
        let parts = long.split(separator: " ")
        guard parts.count == 4, let day = Int(parts[1]), let month = Day.months.firstIndex(of: String(parts[2])), let year = Int(parts[3]) else { return nil }
        self.init(year, month + 1, day)
    }

    /// The day that it is on a phone at this moment. School letters use the Gregorian calendar, whatever the phone shows.
    public init(_ moment: Date, in zone: TimeZone) {
        let parts = Day.calendar(zone).dateComponents([.year, .month, .day], from: moment)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    public static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

/// What the phone knows when a letter is read.
@Generable public struct Today {
    public var day: Day
    /// Whether 3/4 is the 3rd of April here, and not the 4th of March.
    public var dayFirst: Bool
}
