import Foundation
@testable import LettersKit
import Testing

/// Saturday 2 January 2027.
private let today = Today(day: Day(year: 2027, month: 1, day: 2), dayFirst: true)
private let american = Today(day: Day(year: 2027, month: 1, day: 2), dayFirst: false)

/// Such as "2027-02-05 09:15-15:00", with "..2027-02-12" after the day for several days.
private func read(_ letter: String, _ today: Today = today) -> [String] {
    func iso(_ day: Day) -> String { String(format: "%04d-%02d-%02d", day.year, day.month, day.day) }
    return findDates(letter, today).days.map { day in
        ([iso(day.day) + (day.lastDay.map { ".." + iso($0) } ?? "")] + day.times.map { $0.starts + ($0.ends.map { "-" + $0 } ?? "") }).joined(separator: " ")
    }
}

@Test func countsDaysRight() {
    #expect(Day(2027, 1, 2)!.long == "Saturday 2 January 2027")
    #expect(Day(2028, 2, 29)!.long == "Tuesday 29 February 2028")
    #expect(Day(2028, 2, 29)!.next == Day(2028, 3, 1)!)
    #expect(Day(2026, 12, 31)!.next == Day(2027, 1, 1)!)
    #expect(Day(2027, 2, 29) == nil && Day(2027, 4, 31) == nil && Day(2027, 13, 1) == nil)
    #expect(Day(long: "Friday 5 February 2027") == Day(2027, 2, 5)!)
    // The same as Foundation, for twelve years.
    let zone = TimeZone(identifier: "Europe/London")!
    var day = Day(2020, 1, 1)!, date = Day.calendar(zone).date(from: DateComponents(year: 2020, month: 1, day: 1, hour: 12))!
    for _ in 0 ..< 4400 {
        #expect(Day(date, in: zone) == day)
        #expect(Day.calendar(zone).component(.weekday, from: date) == (day.weekday + 1) % 7 + 1)
        day = day.next
        date = Day.calendar(zone).date(byAdding: .day, value: 1, to: date)!
    }
}

@Test(arguments: [
    ("We visit the museum on 5 February.", "2027-02-05"),
    ("We visit the museum on Friday 5th February 2027 at 9.15am.", "2027-02-05 09:15"),
    ("Museum: Friday, 5 Feb, 09:15–15:00", "2027-02-05 09:15-15:00"),
    ("Museum on the 5th of February from 9am to 3pm", "2027-02-05 09:00-15:00"),
    ("Museum on February 5, 2027, 9-10am", "2027-02-05 09:00-10:00"),
    ("Museum on Feb. 5th at 11-1pm", "2027-02-05 11:00-13:00"),
    ("Museum on 2027-02-05 at 18:30", "2027-02-05 18:30"),
    ("Museum on 05/02/2027", "2027-02-05"),
    ("Museum on 5.2.27 at noon", "2027-02-05 12:00"),
    ("Museum on 25/12/26 and sports day 5/6/27.", "2027-06-05"),
    ("Please pay by 5/2. We need 1/2 a cup of sugar.", "2027-02-05"),
    ("Half term is 15-19 February.", "2027-02-15..2027-02-19"),
    ("Half term: Monday 15 to Friday 19 February", "2027-02-15..2027-02-19"),
    ("Half term: Monday 15 February – Friday 19 February 2027", "2027-02-15..2027-02-19"),
    ("Closed from 21 December 2027 until 4 January", "2027-12-21..2028-01-04"),
    ("Closed from 21 December to 4 January 2028", "2027-12-21..2028-01-04"),
    ("Disco on Friday 5th at 6pm", "2027-02-05 18:00"),
    ("Collect them at 3:15 on 5 February", "2027-02-05 15:15"),
    ("The fee is £9.15 for 5 February", "2027-02-05"),
    ("Year 6, 5 February", "2027-02-05"),
    ("Visit the farm on 5\nFebruary at 2 o'clock", "2027-02-05 14:00"),
    ("Museum trip\nDate: 5 February\nTime: 9.15am to 3pm", "2027-02-05 09:15-15:00"),
    ("Movie night! Friday, February 5th from 6:00 PM - 8:00 PM", "2027-02-05 18:00-20:00"),
    ("Clay club Wed 10th Feb 3.30pm-4.30pm", "2027-02-10 15:30-16:30"),
    ("Open morning on Monday, 8th of March 2027 (9:00 a.m.)", "2027-03-08 09:00"),
    ("Drop in between 5 and 7pm on 4 March", "2027-03-04 17:00-19:00"),
    ("Year 4 May Fair on 8 May, 12 noon", "2027-05-08 12:00"),
    ("Coach: 5 February 2027 10:00", "2027-02-05 10:00"),
    ("Coach: Friday 5 February 9.15", "2027-02-05 09:15"),
    ("Office 020 7946 0958, Mon-Fri 9am-5pm. Slips are due by Friday 29th January!", "2027-01-29"),
    ("PLEASE NOTE: INSET DAY ON FRIDAY 5TH FEBRUARY", "2027-02-05"),
    ("In May 12 children swam. On 5 May we rest.", "2027-05-05"),
])
func readsOneDay(letter: String, expected: String) { #expect(read(letter) == [expected]) }

@Test(arguments: [
    "Year 3 marches on. You may 5 times. Call 01632 960 123 or 24/7. Room 12, pages 3-5.", "In May we rest. February is cold.",
    "It is 50% off, £5.20 each, and version 1.2.3.", "On 31 February we fly.", "",
])
func findsNoDayWhereNoneIs(letter: String) { #expect(read(letter).isEmpty) }

@Test func givesEachTimeToItsDay() {
    #expect(read("The trip is on 5 February at 9am, and the disco is on 8 March at 6pm.") == ["2027-02-05 09:00", "2027-03-08 18:00"])
    #expect(read("At 9am on 5 February we swim and at 2pm on 8 March we sing.") == ["2027-02-05 09:00", "2027-03-08 14:00"])
    #expect(read("Swimming on 5, 6 and 8 February at 9am.") == ["2027-02-05 09:00", "2027-02-06 09:00", "2027-02-08 09:00"])
    #expect(read("5 Feb  Museum  9.15am\n8 Mar  Disco\n9 Mar  Parents' evening  17:00 to 19:30") == ["2027-02-05 09:15", "2027-03-08", "2027-03-09 17:00-19:30"])
    #expect(read("We visit the museum on 5 February. The coach leaves at 9.15am. We are back at 3pm.\nMoney is due by 29 January.") == ["2027-01-29", "2027-02-05 09:15 15:00"])
}

@Test func readsSeveralDaysInOnePlace() {
    #expect(read("Parents' evening: Thursday 11th and Friday 12th February, 4pm to 7pm") == ["2027-02-11 16:00-19:00", "2027-02-12 16:00-19:00"])
    #expect(read("Clinics on the 5th and 12th of March") == ["2027-03-05", "2027-03-12"])
    #expect(read("Newsletter\n• Tues 9th Feb – Safer Internet Day\n• Fri 12th Feb: break up at 2.15pm\n• Mon 22nd Feb – back at 8.45am") == ["2027-02-09", "2027-02-12 14:15", "2027-02-22 08:45"])
}

@Test func worksOutTheYear() {
    let november = Today(day: Day(year: 2026, month: 11, day: 20), dayFirst: true)
    #expect(read("Trip on 5 February, concert on 18 December.", november) == ["2026-12-18", "2027-02-05"])
    // An old letter that is read late.
    let late = findDates("10 September 2026\nDear parents,\nThe fair is on 3 October. Thank you for 2 September. The play is on 5 March.", today)
    #expect(late.days.map(\.day) == [Day(2027, 3, 5)!])
    #expect(late.past == ["Saturday 3 October 2026", "Wednesday 2 September 2026"])
    // 2026 has a Monday 5 October, and 2027 doesn't.
    #expect(findDates("Thank you for Monday 5 October", today).past == ["Monday 5 October 2026"])
    #expect(read("Term dates 2027/28\nHalf term: 14-18 February") == ["2028-02-14..2028-02-18"])
    #expect(read("The leap day party is on 29 February.").isEmpty)
}

@Test func saysSoWhenTheLetterContradictsItself() {
    let day = findDates("Museum on Tuesday 5 February 2027", today).days[0]
    #expect(day.day == Day(2027, 2, 5)!)
    #expect(day.note == "The letter says Tuesday, but this is a Friday")
}

@Test func leavesOutTheDayOfTheLetter() {
    #expect(read("St Mary's School\n1 January 2027\nDear parents,\nThe trip is on 5 February.") == ["2027-02-05"])
    #expect(read("St Mary's School, 2 January 2027\nDear parents,\nThe trip is on 5 February.") == ["2027-02-05"])
    // A poster has its day at the top too.
    #expect(read("Museum trip\n5 February 2027\nDear parents, we go to the museum.") == ["2027-02-05"])
}

@Test func readsNumbersAsTheyAreWrittenHere() {
    #expect(read("Trip on 3/4/2027") == ["2027-04-03"])
    #expect(read("Trip on 3/4/2027", american) == ["2027-03-04"])
    #expect(read("Trip on 25/4/2027", american) == ["2027-04-25"])
    // 3 April 2027 is a Saturday, and 4 March a Thursday.
    #expect(read("Trip on Thursday 3/4/2027") == ["2027-03-04"])
    #expect(read("Concert March 12\nApril 5 trip", american) == ["2027-03-12", "2027-04-05"])
}

@Test func namesWhatItCantPlace() {
    #expect(findDates("Bring a hat on 31 June. See you next Tuesday, and tomorrow. Chess is every Friday.", today).unclear == ["31 June", "next Tuesday", "tomorrow"])
    #expect(findDates("The trip is on Friday 5 February. On Friday bring lunch.", today).unclear.isEmpty)
}

@Test func givesTheModelOnlyWhatIsNextToTheDay() {
    let day = findDates("Welcome back.\nMuseum trip\nFriday 5 February\nBring lunch.\n8 March: disco", today).days[0]
    #expect(day.around == "Welcome back.\nMuseum trip\nFriday 5 February\nBring lunch.")
    #expect(day.sentence == "Museum trip Friday 5 February Bring lunch.")
}

@Test func keepsTheRowsOfATableInAPhoto() {
    let seen = [
        SeenWords(text: "5 February", left: 0.1, top: 0.20, height: 0.03), SeenWords(text: "8 March", left: 0.1, top: 0.25, height: 0.03),
        SeenWords(text: "Museum 9.15am", left: 0.5, top: 0.205, height: 0.03), SeenWords(text: "Disco", left: 0.5, top: 0.248, height: 0.03),
    ]
    #expect(letterText(from: seen) == "5 February Museum 9.15am\n8 March Disco")
}
