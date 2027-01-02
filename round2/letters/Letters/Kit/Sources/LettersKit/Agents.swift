import Swarm

/// One date as the model reads it. It copies what is written, and `sortDates` works out the rest.
@Generable public struct FoundDate {
    /// A short name for what happens, such as "Museum trip, Year 4". With the place, if the letter says it.
    public var title: String
    /// The day of the month, 1 to 31.
    public var day: Int
    /// The month, 1 to 12.
    public var month: Int
    /// The year. Only if the letter writes a year with this date.
    public var year: Int?
    /// The day of the week, as the letter writes it with this date, such as Friday.
    public var weekday: String?
    /// The last day of the month it goes on until. Only if it lasts several days.
    public var lastDay: Int?
    /// The month of the last day, 1 to 12. Only if it lasts several days.
    public var lastMonth: Int?
    /// When it starts, such as 09:00 or 15:30. Only if the letter says a time.
    public var starts: String?
    /// When it ends, such as 15:30. Only if the letter says it.
    public var ends: String?
}

/// What goes on the calendar. The person sees each field just as it is before saying yes.
@Generable public struct SchoolEvent {
    public var title: String
    /// Such as "Sunday 31 January 2027", or "Monday 15 February 2027 to Friday 19 February 2027".
    public var day: String
    /// Such as "09:00 to 15:30", "09:00" or "all day".
    public var time: String
}

/// The dates of one letter, sorted by what to do with them.
@Generable public struct SortedDates {
    public var events: [SchoolEvent]
    /// How many are over.
    public var past: Int
    /// What doesn't fit together, in words for the person. These are never added.
    public var unclear: [String]
}

public let today = Tool<Nothing, String>("today", "Looks up today's date, such as 2027-01-31.", does: .reads, sends: .nowhere)
public let findOnCalendar = Tool<SchoolEvent, String?>(
    "find_on_calendar", "Looks on the calendar for the same event.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let addEvent = Tool<SchoolEvent, Nothing>("add_event", "Add to your calendar", does: .changes, sends: .nowhere)

public let schoolLetter = #Agent("school_letter", "Finds the dates in a school letter and puts them on the calendar.") { (text: String) in
    guard hasWords(text) else { return noWords }
    let day = try await today()
    let found = try await ask(
        """
        List everything in this school letter that happens on a date, or has to be done by a date. Use the dates as they are written. \
        Leave out the date the letter itself was written. If it has no dates, the list is empty.
        """, about: text, as: [FoundDate].self, long: .inPieces)
    let dates = sortDates(found, text, day)
    let there = try await collect(dates.events) { event in
        let same = try await findOnCalendar(event)
        return same ?? ""
    }
    let new = leaveOut(dates.events, there)
    for event in new {
        try await addEvent(event)
    }
    return report(new, there, dates)
}
