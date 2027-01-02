import Foundation

/// The days of letters are always those of the Gregorian calendar, also on a phone that shows another one.
private func gregorian(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
}

extension Phone {
    /// What a phone with this time zone and language says about a moment.
    public init(_ now: Date, zone: TimeZone = .current, locale: Locale = .current) {
        let day = Day(now, zone: zone), order = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) ?? "dM"
        let month = order.firstIndex { "ML".contains($0) } ?? order.endIndex
        self.init(year: day.year, month: day.month, day: day.day, monthFirst: month < order.firstIndex(of: "d") ?? order.startIndex)
    }
}

extension Day {
    /// The day of a moment.
    public init(_ date: Date, zone: TimeZone = .current) {
        let parts = gregorian(zone).dateComponents([.year, .month, .day], from: date)
        self.init(parts.year!, parts.month!, parts.day!)!
    }

    /// The moment when a clock on the wall shows this many minutes after midnight on this day. Nil if the phone can't tell.
    public func date(at minutes: Int = 0, zone: TimeZone = .current) -> Date? {
        gregorian(zone).date(from: DateComponents(year: year, month: month, day: day, hour: minutes / 60, minute: minutes % 60))
    }

    /// The first moment after this day. Not every day has 24 hours.
    public func end(zone: TimeZone = .current) -> Date? { date(zone: zone).flatMap { gregorian(zone).date(byAdding: .day, value: 1, to: $0) } }
}

extension Hours {
    /// The time on the wall at a moment, and when it ends.
    public init(from start: Date, to end: Date? = nil, zone: TimeZone = .current) {
        func minutes(_ date: Date) -> Int {
            let parts = gregorian(zone).dateComponents([.hour, .minute], from: date)
            return parts.hour! * 60 + parts.minute!
        }
        self.init(start: minutes(start), end: end.map(minutes))
    }
}
