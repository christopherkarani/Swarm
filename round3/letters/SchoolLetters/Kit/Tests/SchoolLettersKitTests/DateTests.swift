import Foundation
@testable import SchoolLettersKit
import Testing

private func phone(_ year: Int = 2027, _ month: Int = 1, _ day: Int = 2, monthFirst: Bool = false) -> Phone { Phone(year: year, month: month, day: day, monthFirst: monthFirst) }
private func iso(_ day: Day) -> String { "\(day.year)-\(day.month)-\(day.day)" }
private func days(_ text: String, _ phone: Phone = phone()) -> [String] { LetterText(text, phone).mentions.map { iso($0.day) + ($0.until.map { " to \(iso($0))" } ?? "") } }

@Test(arguments: [
    ("Trip on Friday 12 March.", ["2027-3-12"]),
    ("Trip on Fri. 12th of March 2028", ["2028-3-12"]),
    ("Trip on March 12, 2028 and lunch", ["2028-3-12"]),
    ("Trip on December 3rd", ["2027-12-3"]),
    ("Trip on 2027-03-12.", ["2027-3-12"]),
    ("Trip on 12/03/2027", ["2027-3-12"]),
    ("Trip on 12/3/27 at 9", ["2027-3-12"]),
    ("Ausflug am 12. März, Elternabend am 14.4. um 19 Uhr", ["2027-3-12", "2027-4-14"]),
    ("Ferien vom 29.3.2027 bis 9.4.2027", ["2027-3-29 to 2027-4-9"]),
    ("Projekttage 12.-14. Mai", ["2027-5-12 to 2027-5-14"]),
    ("Sortie le vendredi 5 février", ["2027-2-5"]),
    ("Camp is 12-14 May 2027", ["2027-5-12 to 2027-5-14"]),
    ("Camp is from Wednesday 12 to Friday 14 May", ["2027-5-12 to 2027-5-14"]),
    ("Closed 29 March to 12 April", ["2027-3-29 to 2027-4-12"]),
    ("Closed from 20 December until 3 January 2028", ["2027-12-20 to 2028-1-3"]),
    ("Concerts on 3, 4 and 5 May", ["2027-5-3", "2027-5-4", "2027-5-5"]),
    ("Meetings on Monday 8 and Tuesday 9 February", ["2027-2-8", "2027-2-9"]),
    ("The trip is on Friday 12\nMarch at 9am", ["2027-3-12"]),
    ("Year 3, 12 March", ["2027-3-12"]),
    ("Years 5 and 6, 12 March", ["2027-3-12"]),
    ("Year 3 may come. The price is £12.30 or 1/2 price, from 9-11, room 4, open 24/7, at 9.10.", []),
    ("On 31 February", []),
    ("Call 020 7946 0123 by 9.30", []),
])
func findsDates(_ text: String, _ expected: [String]) { #expect(days(text) == expected) }

@Test func picksTheYear() {
    #expect(days("Trip on 20 January", phone(2026, 12, 15)) == ["2027-1-20"])
    #expect(days("Trip on 30 December", phone(2027, 1, 2)) == ["2026-12-30"])
    // The weekday says which year: 12 March 2026 was a Thursday.
    #expect(days("Trip on Thursday 12 March") == ["2026-3-12"])
    // An old letter is about the days after it.
    #expect(days("1 September 2025\n\nDear parents, the play is on 3 October.") == ["2025-9-1", "2025-10-3"])
    #expect(days("Dear parents, in the play of 3 October 2025 we sang. The next is on 4 February.") == ["2025-10-3", "2027-2-4"])
    #expect(days("Party on 29 February") == ["2028-2-29"])
}

@Test func tellsDayFromMonth() {
    #expect(days("Trip on 3/12", phone(monthFirst: true)) == ["2027-3-12"])
    #expect(days("Trip on 3/12") == ["2027-12-3"])
    #expect(days("Trip on 3/12, back 3/15", phone()) == ["2027-3-12", "2027-3-15"])
    #expect(days("Trip on Tuesday 5/4/2027") == ["2027-5-4"])
}

@Test func saysWhenTheWeekdayIsWrong() {
    let reading = sortDates("Trip on Tuesday 12 March 2027", phone(), [LetterDate(title: "Trip", date: "12 March", time: nil)])
    #expect(reading.events.first?.check == "The letter says Tuesday, but this day is a Friday")
}

@Test(arguments: [
    ("at 9am", "09:00"), ("9.30am to 3pm", "09:30 to 15:00"), ("9-11am", "09:00 to 11:00"), ("11-1pm", "11:00 to 13:00"), ("at 3.30", "15:30"),
    ("15:30-16:15", "15:30 to 16:15"), ("19.30 Uhr", "19:30"), ("at 12 noon", "12:00"), ("12.15pm", "12:15"), ("at 9.", "09:00"), ("7 in the evening", "19:00"),
    ("Parents' evening 7:30", "19:30"), ("à 15h30", "15:30"), ("from 2 p.m. until 4 p.m.", "14:00 to 16:00"), ("8:45", "08:45"),
])
func readsTimes(_ text: String, _ expected: String) { #expect(LetterText.clocks(in: text).first?.written == expected) }

@Test(arguments: ["£3.50", "Year 9", "at 6 High Street", "30 children", "ratio 1.25", "room 12", "3-4 parents"])
func takesNothingElseForATime(_ text: String) { #expect(LetterText.clocks(in: text).isEmpty) }

@Test func eachDateGetsItsOwnTime() {
    let list = "Dates for your diary\n12 March  Museum trip  9am\n19 March  Bake sale\n26 March\nSports day, 1pm to 3pm\nThe office is open at 8:00."
    let found = [LetterDate(title: "Museum trip", date: "12 March", time: nil), LetterDate(title: "Bake sale", date: "19 March", time: "9am"), LetterDate(title: "Sports day", date: "26 March", time: "1pm")]
    let events = sortDates(list, phone(), found).events
    #expect(events.map(\.time) == ["09:00", nil, "13:00 to 15:00"])
    #expect(events.last?.letter == "26 March Sports day, 1pm to 3pm")
}

@Test func twoEventsOnOneDayStayTwo() {
    let line = "On 12 May, Year 3 sports day is at 9am and Year 4 sports day is at 1pm."
    let events = sortDates(line, phone(), [LetterDate(title: "Year 3 sports day", date: "12 May", time: "9am"), LetterDate(title: "Year 4 sports day", date: "12 May", time: "1pm")]).events
    #expect(events.map(\.time) == ["09:00", "13:00"])
    let joined = sortDates("12 May: cake sale and book fair", phone(), [LetterDate(title: "Cake sale", date: "12 May", time: nil), LetterDate(title: "Book fair", date: "12 May", time: nil)]).events
    #expect(joined.map(\.title) == ["Cake sale / Book fair"])
}

@Test func leavesOutWhatIsPastAndSaysSo() {
    let reading = sortDates("The fair was on 18 December. The play is on 4 February.", phone(), [LetterDate(title: "Fair", date: "18 December", time: nil), LetterDate(title: "Play", date: "4 February", time: nil)])
    #expect(reading.events.map(\.title) == ["Play"])
    #expect(reading.notes == ["Already past, so not added: Fair, Friday 18 December 2026."])
}

@Test func knowsTheSameEvent() {
    let day = Day(2027, 3, 12)!
    let mine = Entry(title: "Museum trip", day: day, clock: Hours(start: 540), words: "")
    #expect(mine.isSame(as: Entry(title: "museum", day: day)))
    #expect(!mine.isSame(as: Entry(title: "Museum trip", day: Day(2027, 3, 13)!)))
    #expect(!mine.isSame(as: Entry(title: "Dentist", day: day, clock: Hours(start: 540))))
    #expect(!Entry(title: "Year 3 concert", day: day).isSame(as: Entry(title: "Year 4 concert", day: day)))
}

@Test func daysAndClocksAreReadBack() {
    for number in 0 ..< 1500 {
        let day = Day(2026, 1, 1)!.number + number
        guard let one = (2026 ... 2030).lazy.flatMap({ y in (1 ... 12).lazy.flatMap { m in (1 ... 31).lazy.compactMap { Day(y, m, $0) } } }).first(where: { $0.number == day }) else { Issue.record("No day \(number)"); return }
        #expect(Day(written: one.written) == one)
    }
    #expect(Day(2027, 1, 2)!.written == "Saturday 2 January 2027")
    for clock in [Hours(start: 5), Hours(start: 540, end: 930)] { #expect(Hours(written: clock.written) == clock) }
    #expect(Entry(title: "Camp", day: Day(2027, 5, 12)!, until: Day(2027, 5, 14), clock: Hours(start: 540)).span! == (540, Day(2027, 5, 14)!, 1439))
}

@Test func aTableOnAPhotoKeepsItsRows() {
    let page = SeenLine.page([
        SeenLine("Museum trip", left: 0.5, top: 0.201, height: 0.02), SeenLine("19 March", left: 0.1, top: 0.25, height: 0.02),
        SeenLine("12 March", left: 0.1, top: 0.2, height: 0.02), SeenLine("Bake sale", left: 0.5, top: 0.249, height: 0.02),
    ])
    #expect(page == "12 March  Museum trip\n19 March  Bake sale")
}

@Test func readsAWholeLetter() {
    let text = """
    Hillside Primary School
    14 December 2026

    Dear Parents and Carers,

    SPRING TERM
    Term starts on Tuesday 5 January. Our class assembly will be held in the main hall on Thurs 21st
    January at 2.15pm, and everyone is welcome. Year 3 may bring recorders. Tickets cost £2.50.
    Parents' evening: Wed 10 Feb, 4.30-7.30pm
    Half term: Mon 15 - Fri 19 February
    Mrs. Jones needs the forms by 29/1/27. Call 01234 567890 between 8.30 and 4.
    """
    let said = [
        ("Term starts", "Tuesday 5 January", nil), ("Class assembly", "Thurs 21st January", "2.15pm"), ("Parents' evening", "Wed 10 Feb", "4.30-7.30pm"),
        ("Half term", "Mon 15 - Fri 19 February", nil), ("Return forms", "29/1/27", nil), ("Letter", "14 December 2026", nil),
    ] as [(String, String, String?)]
    let reading = sortDates(text, phone(), said.map { LetterDate(title: $0.0, date: $0.1, time: $0.2) })
    #expect(reading.events.map { [$0.title, $0.day, $0.until ?? "", $0.time ?? "", $0.check ?? ""].filter { !$0.isEmpty }.joined(separator: ", ") } == [
        "Term starts, Tuesday 5 January 2027",
        "Class assembly, Thursday 21 January 2027, 14:15",
        "Return forms, Friday 29 January 2027",
        "Parents' evening, Wednesday 10 February 2027, 16:30 to 19:30",
        "Half term, Monday 15 February 2027, Friday 19 February 2027",
    ])
    #expect(reading.events[2].letter == "Mrs. Jones needs the forms by 29/1/27.")
    #expect(reading.notes == ["Already past, so not added: Letter, Monday 14 December 2026."])
}

@Test func usesThePhonesOwnTime() {
    let london = TimeZone(identifier: "Europe/London")!, auckland = TimeZone(identifier: "Pacific/Auckland")!
    let evening = Date(timeIntervalSince1970: 1_798_848_000 + 20 * 3600) // 2 January 2027, 20:00 in London
    let here = Phone(evening, zone: london, locale: Locale(identifier: "en_GB")), there = Phone(evening, zone: auckland, locale: Locale(identifier: "en_US"))
    #expect((here.year, here.month, here.day, here.monthFirst) == (2027, 1, 2, false))
    #expect((there.year, there.month, there.day, there.monthFirst) == (2027, 1, 3, true))
    // The clocks change on 28 March 2027, and 9 in the morning stays 9 in the morning.
    let change = Day(2027, 3, 28)!
    #expect(Hours(from: change.date(at: 540, zone: london)!, zone: london).written == "09:00")
    #expect(change.end(zone: london)!.timeIntervalSince(change.date(zone: london)!) == 23 * 3600)
}
