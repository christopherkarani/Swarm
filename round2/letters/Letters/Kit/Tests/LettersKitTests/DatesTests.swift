import Foundation
@testable import LettersKit
import Swarm
import Testing

private func sort(_ date: FoundDate, _ text: String, today: String = "2027-01-02") throws -> SortedDates { try sortDates([date], text, today) }

@Test func worksOutTheYear() throws {
    #expect(try sort(found("Fair", 12, 6), "Fair on 12 June").events.first?.day == "Saturday 12 June 2027")
    // In autumn, January is next year.
    #expect(try sort(found("Play", 14, 1), "Play on 14 January", today: "2026-11-20").events.first?.day == "Thursday 14 January 2027")
    // A day that just went by isn't next year's.
    #expect(try sort(found("Play", 30, 12), "Play on 30 December").past == 1)
    // A year the model made up isn't used. One in the letter is.
    #expect(try sort(found("Fair", 12, 6, year: 2024), "Fair on 12 June").events.first?.day == "Saturday 12 June 2027")
    #expect(try sort(found("Fair", 12, 6, year: 2028), "Fair on 12/06/28").events.first?.day == "Monday 12 June 2028")
    #expect(try sort(found("Fair", 2, 1), "Fair today, 2 January").events.count == 1)
}

@Test func leavesOutWhatCannotBeRight() throws {
    #expect(try sort(found("Trip", 31, 2), "Trip on 31 February").unclear == ["Trip, 31 February: this day doesn't exist"])
    #expect(try sort(found("Trip", 5, 13), "Trip on 5").unclear.count == 1)
    #expect(try sort(found("Trip", 8, 1), "Trip next Friday").unclear == ["Trip, 8 January: the letter doesn't have this date in numbers"])
    #expect(try sort(found("Trip", 28, 1, weekday: "Friday"), "Trip on Friday 28 January").unclear
        == ["Trip, 28 January: the letter says Friday, but Thursday 28 January 2027 is a Thursday"])
    // A weekday the model made up, or can't be read, doesn't count.
    #expect(try sort(found("Trip", 28, 1, weekday: "Monday"), "Trip this month, 28 January").events.count == 1)
    #expect(try sort(found("Trip", 28, 1, weekday: "Freitag"), "Ausflug, Freitag 28 Januar").events.count == 1)
    #expect(try sort(found(" ", 28, 1), "28 January").events.isEmpty)
    #expect(throws: (any Error).self) { try sort(trip, "", today: "soon") }
}

private let trip = found("Trip", 28, 1)

@Test(arguments: [
    ("09:00", "15:30", "9.00 to 15.30", "09:00 to 15:30"), ("9am", "3:30pm", "9am to 3:30pm", "09:00 to 15:30"),
    ("18:00", nil, "at 6pm", "18:00"), ("12:00", nil, "at noon", "12:00"), ("0900", nil, "0900", "09:00"),
    ("08:00", nil, "no time here", "all day"), (nil, "15:00", "until 15:00", "all day"), ("15:00", "14:00", "15:00 14:00", "15:00"),
    ("25:00", nil, "25:00", "all day"), ("later", nil, "later", "all day"),
] as [(String?, String?, String, String)]) func readsTimes(starts: String?, ends: String?, text: String, time: String) throws {
    #expect(try sort(found("Trip", 28, 1, starts: starts, ends: ends), "28 January " + text).events.first?.time == time)
}

@Test func severalDaysGoOverAMonthAndAYear() throws {
    #expect(try sort(found("Camp", 30, 5, to: 3), "30 May to 3 June").events.first?.day == "Sunday 30 May 2027 to Thursday 3 June 2027")
    #expect(try sort(found("Holiday", 20, 12, to: 4, 1), "20 December to 4 January", today: "2026-12-28").events.first?.day
        == "Sunday 20 December 2026 to Monday 4 January 2027")
    #expect(try sort(found("Camp", 30, 5, to: 30), "30 May").events.first?.day == "Sunday 30 May 2027")
}

@Test func aDateThatIsSaidTwiceIsOneEvent() throws {
    let twice = try sortDates([found("Museum trip", 29, 1), found("Trip to the museum", 29, 1, starts: "09:00"), found("Cake sale", 29, 1)], "29 January 09:00", "2027-01-02")
    #expect(twice.events.map(\.title) == ["Museum trip", "Cake sale"])
    #expect(twice.events.map(\.time) == ["09:00", "all day"])
}

@Test func knowsTheSameTitleInOtherWords() {
    #expect(isSameTitle("Parents' evening", "parents evening"))
    #expect(isSameTitle("Museum trip", "Year 4 trip to the Science Museum"))
    #expect(isSameTitle("Année 4", "annee 4"))
    #expect(!isSameTitle("Year 4 assembly", "Year 5 assembly"))
    #expect(!isSameTitle("Museum trip", "Cake sale"))
    #expect(!isSameTitle("Sports day", "Day off"))
    #expect(!isSameTitle("School", "Class"))
}

@Test func eventsGoIntoTheLocalDay() throws {
    // The clocks go forward at 1:00 on 28 March.
    let day = SchoolEvent(title: "Fair", day: "Sunday 28 March 2027", time: "09:00")
    #expect(try day.span(in: london) == Span(start: time(2027, 3, 28, 9), end: time(2027, 3, 28, 10), isAllDay: false))
    #expect(throws: (any Error).self) { try SchoolEvent(title: "Fair", day: "soon", time: "all day").span(in: london) }
}

@Test func saysEverythingThatWasLeftOut() {
    let dates = SortedDates(events: [], past: 2, unclear: ["Trip, 31 February: this day doesn't exist"])
    #expect(report([], [], dates) == "Left out 2 dates in the past.\nNot added, please check the letter:\n• Trip, 31 February: this day doesn't exist")
}
