import Foundation
import Swarm

/// Money is a whole number of cents everywhere, and never a `Double`. That keeps every sum exact.
public enum Money {
    /// More than this is a typing mistake, and far from where a sum could overflow.
    static let most = 99_999_999_999

    /// Reads what a person typed, such as "12", "12.5", "12,50" or "1,234.50". Throws when it could mean two things.
    public static func cents(_ text: String) throws -> Int {
        let typed = text.filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
        let problem = Failure(problem: "“\(text)” is not an amount. Write it like 12.50")
        var units: [[Int]] = [[]], marks: [Character] = []
        for character in typed {
            if character.unicodeScalars.count == 1, character.unicodeScalars.first!.properties.numericType == .decimal, let digit = character.wholeNumberValue {
                units[units.count - 1].append(digit)
            } else if [".", ",", "٫", "٬"].contains(character) {
                marks.append(character)
                units.append([])
            } else {
                throw problem
            }
        }
        var decimals: [Int] = []
        if let last = marks.last {
            let after = units.last!.count
            let isOnlyOne = marks.filter { $0 == last }.count == 1
            if isOnlyOne, after == 1 || after == 2 {
                decimals = units.removeLast()
                marks.removeLast()
            } else if marks.count == 1, after == 3 {
                // 1,234 is a thousand in one country and a little more than one in another.
                throw Failure(problem: "“\(text)” can be read in two ways. Write it without a mark for thousands, like 1234.00")
            }
            // What is left are marks for thousands: all the same, with three digits after each.
            guard Set(marks).count <= 1, !marks.contains(last) || decimals.isEmpty, units.dropFirst().allSatisfy({ $0.count == 3 }),
                  marks.isEmpty || (1 ... 3).contains(units[0].count) else { throw problem }
        }
        let whole = units.flatMap { $0 }
        guard !(whole.isEmpty && decimals.isEmpty) else { throw problem }
        guard whole.count <= 9 else { throw Failure(problem: "“\(text)” is too much for this book") }
        while decimals.count < 2 { decimals.append(0) }
        return (whole + decimals).reduce(0) { $0 * 10 + $1 }
    }

    /// Such as "1,234.50 EUR". The same on every phone, so that a saved change can be read again.
    public static func text(_ cents: Int, _ currency: String) -> String { "\(digits(cents, thousands: ",")) \(currency)" }

    /// Such as "1234.50", to type over.
    public static func plain(_ cents: Int) -> String { digits(cents, thousands: "") }

    private static func digits(_ cents: Int, thousands: String) -> String {
        let size = cents.magnitude, whole = Array(String(size / 100)), rest = size % 100
        var grouped = ""
        for (index, digit) in whole.enumerated() {
            if index > 0, (whole.count - index) % 3 == 0 { grouped += thousands }
            grouped.append(digit)
        }
        return "\(cents < 0 ? "-" : "")\(grouped).\(rest < 10 ? "0" : "")\(rest)"
    }
}

/// Days are saved as text such as "2027-01-31", so that a trip to another time zone moves no purchase to another month.
public enum Day {
    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)   // Also on a phone that is set to another calendar.
        calendar.timeZone = zone
        return calendar
    }

    private static func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }

    public static func text(_ date: Date, in zone: TimeZone = .current) -> String {
        let parts = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return "\(parts.year!)-\(two(parts.month!))-\(two(parts.day!))"
    }

    /// Noon on that day. Nil when there is no such day.
    public static func date(_ day: String, in zone: TimeZone = .current) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.map(\.count) == [4, 2, 2], let year = Int(parts[0]), let month = Int(parts[1]), let number = Int(parts[2]) else { return nil }
        let date = calendar(zone).date(from: DateComponents(year: year, month: month, day: number, hour: 12))
        return date.flatMap { text($0, in: zone) == day ? $0 : nil }
    }

    /// Such as "2027-01".
    public static func month(_ date: Date, in zone: TimeZone = .current) -> String { String(text(date, in: zone).prefix(7)) }

    public static func isMonth(_ month: String) -> Bool { date(month + "-01") != nil }

    /// The month this many months later, or earlier when it is negative.
    public static func month(_ month: String, plus count: Int) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return month }
        let all = parts[0] * 12 + parts[1] - 1 + count
        return "\(all / 12)-\(two(all % 12 + 1))"
    }

    /// Such as "January 2027".
    public static func name(ofMonth month: String) -> String {
        let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, names.indices.contains(parts[1] - 1) else { return month }
        return "\(names[parts[1] - 1]) \(parts[0])"
    }
}
