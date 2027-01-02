import Foundation

/// A month of the ordinary (Gregorian) calendar, whatever calendar the phone shows.
public struct Month: Sendable, Hashable, Comparable {
    public let year: Int
    public let number: Int
    private static let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// Such as 2027-01.
    public init?(_ id: String) {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2, id.allSatisfy({ $0.isASCII }), let year = Int(parts[0]), let number = Int(parts[1]),
              year > 0, (1 ... 12).contains(number) else { return nil }
        (self.year, self.number) = (year, number)
    }

    /// Such as January 2027.
    public init?(name: String) {
        let parts = name.split(separator: " ")
        guard parts.count == 2, let number = Self.names.firstIndex(of: String(parts[0])), let year = Int(parts[1]), (1 ... 9999).contains(year) else { return nil }
        (self.year, self.number) = (year, number + 1)
    }

    /// The month of a moment where the person is.
    public init(of date: Date, in zone: TimeZone = .current) { self.init(Day.id(of: date, in: zone).dropLast(3).description)! }

    public var id: String { Day.padded(year, 4) + "-" + Day.padded(number, 2) }
    public var name: String { "\(Self.names[number - 1]) \(year)" }
    public func moved(by months: Int) -> Month {
        let all = min(max(year * 12 + number - 1 + months, 12), 9999 * 12 + 11)
        return Month("\(Day.padded(all / 12, 4))-\(Day.padded(all % 12 + 1, 2))")!
    }

    public static func < (a: Month, b: Month) -> Bool { (a.year, a.number) < (b.year, b.number) }
}

/// Days are kept as text such as 2027-01-31, so a purchase stays in its month when the person travels.
public enum Day {
    static func padded(_ number: Int, _ width: Int) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    public static func id(of date: Date, in zone: TimeZone = .current) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return "\(padded(parts.year!, 4))-\(padded(parts.month!, 2))-\(padded(parts.day!, 2))"
    }

    /// Nil if there is no such day.
    public static func date(_ id: String, in zone: TimeZone = .current) -> Date? {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.map(\.count) == [4, 2, 2], let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              // Noon is there on every day, also when the clocks change.
              let date = calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: 12)), self.id(of: date, in: zone) == id else { return nil }
        return date
    }
}
