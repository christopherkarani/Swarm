import Foundation
@testable import LettersKit
import Swarm
import SwarmTesting
import Testing

/// A calendar in memory.
actor Book: DateBook {
    private(set) var entries: [Entry]
    private(set) var spans: [Span] = []
    private var problem: (any Error)?
    private var diesAfterSaving = false

    init(_ entries: [Entry] = []) { self.entries = entries }
    func refuses(_ problem: any Error) { self.problem = problem }
    func diesAfterTheNextOne() { diesAfterSaving = true }
    func put(_ entry: Entry) { entries.append(entry) }

    func entries(from start: Date, to end: Date) throws -> [Entry] {
        if let problem { throw problem }
        return entries.filter { $0.start >= start && $0.start < end }
    }

    func add(_ title: String, _ span: Span, key: String) throws {
        entries.append(Entry(title: title, start: span.start, isAllDay: span.isAllDay, key: key))
        spans.append(span)
        if diesAfterSaving { diesAfterSaving = false; throw OutcomeUnknown() }
    }
}

let london: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    return calendar
}()

func time(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    london.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func found(_ title: String, _ day: Int, _ month: Int, year: Int? = nil, weekday: String? = nil, to lastDay: Int? = nil, _ lastMonth: Int? = nil, starts: String? = nil, ends: String? = nil) -> FoundDate {
    FoundDate(title: title, day: day, month: month, year: year, weekday: weekday, lastDay: lastDay, lastMonth: lastMonth, starts: starts, ends: ends)
}

private func phone(_ book: Book, _ model: Scripted) -> World {
    World("test", models: [.standard: model]).using(book, calendar: london, now: { time(2027, 1, 2, 9) })
}

private func reads(_ dates: [FoundDate]...) -> Scripted { Scripted(dates.map { .answer($0) }, reach: .nowhere) }

private let text = "Dear parents, year 4 visits the museum on Friday 29 January, 9:00 to 15:30. Half term is 15 to 19 February."
private let trip = found("Museum trip", 29, 1, weekday: "Friday", starts: "09:00", ends: "15:30")
private let halfTerm = found("Half term", 15, 2, to: 19, 2)

@Test func listsEveryDateAndAddsThemOnlyAfterAYes() async throws {
    let book = Book(), world = phone(book, reads([trip, halfTerm]))
    let run = try await world.start(schoolLetter, text)
    #expect(run.question?.changes.map(\.summary) == [
        "Add to your calendar: day Friday 29 January 2027, time 09:00 to 15:30, title Museum trip",
        "Add to your calendar: day Monday 15 February 2027 to Friday 19 February 2027, time all day, title Half term",
    ])
    #expect(await book.entries.isEmpty)

    #expect(try await world.approve(run).output == "Added 2 dates to your calendar.")
    #expect(await book.spans == [
        Span(start: time(2027, 1, 29, 9), end: time(2027, 1, 29, 15, 30), isAllDay: false),
        Span(start: time(2027, 2, 15), end: time(2027, 2, 19), isAllDay: true),
    ])
}

@Test func aNoAddsNothing() async throws {
    let book = Book(), world = phone(book, reads([trip, halfTerm]))
    let run = try await world.decline(world.start(schoolLetter, text))
    #expect(await book.entries.isEmpty)
    #expect(run.failure.map { inWords($0.problem) } == "OK, nothing was added.")
    #expect(inWords("Allow the calendar") == "Allow the calendar")
}

@Test func theSameLetterTwiceAddsNothingNew() async throws {
    // The second time the model words it differently.
    let book = Book(), world = phone(book, reads([trip], [found("Year 4 trip to the museum", 29, 1)]))
    _ = try await world.startAnswering(.yes, schoolLetter, text)
    let again = try await world.start(schoolLetter, text)
    #expect(again.output == "Already on your calendar: Museum trip.")
    #expect(await book.entries.count == 1)
}

@Test func twoLettersWaitingWithTheSameDateAddItOnce() async throws {
    let book = Book(), world = phone(book, reads([trip], [trip]))
    let one = try await world.start(schoolLetter, text), two = try await world.start(schoolLetter, text + " Reminder.")
    #expect(two.question != nil)
    _ = try await world.approve(one)
    #expect(try await world.approve(two).status == .done)
    #expect(await book.entries.count == 1)
}

@Test func aChangeThatWasCutOffIsLookedUp() async throws {
    let book = Book(), world = phone(book, reads([trip]))
    await book.diesAfterTheNextOne()
    let run = try await world.approve(world.start(schoolLetter, text))
    #expect(run.status == .done)
    #expect(await book.entries.count == 1)
}

@Test func addsOnlyWhatIsNotThere() async throws {
    let book = Book([Entry(title: "MUSEUM", start: time(2027, 1, 29), isAllDay: true)])
    let run = try await phone(book, reads([trip, halfTerm])).startAnswering(.yes, schoolLetter, text)
    #expect(run.output == "Added 1 date to your calendar.\nAlready on your calendar: MUSEUM.")
    #expect(await book.entries.map(\.title) == ["MUSEUM", "Half term"])
}

@Test func aNewTimeIsAskedAbout() async throws {
    let book = Book([Entry(title: "Museum trip", start: time(2027, 1, 29, 8), isAllDay: false)])
    #expect(try await phone(book, reads([trip])).start(schoolLetter, text).question?.changes.count == 1)
}

@Test func aLetterWithoutDatesAsksNothing() async throws {
    let run = try await phone(Book(), reads([])).start(schoolLetter, "Dear parents, thank you for the cakes.")
    #expect(run.output == "I found no dates in this letter.")
}

@Test(arguments: ["", "  \n ", "|. 1"]) func withoutWordsTheModelIsNotAsked(text: String) async throws {
    let model = reads()
    #expect(try await phone(Book(), model).start(schoolLetter, text).output == noWords)
    #expect(await model.requests.isEmpty)
}

@Test func saysWhatTheModelOrTheCalendarCannotDo() async throws {
    let refused = try await phone(Book(), Scripted([.fail(.refused("Apple's model doesn't know this language"))], reach: .nowhere)).start(schoolLetter, text)
    #expect(refused.failure?.problem.contains("doesn't know this language") == true)

    let book = Book()
    await book.refuses(Failure(problem: "Allow the calendar in Settings first"))
    let blocked = try await phone(book, reads([trip])).start(schoolLetter, text)
    #expect(blocked.failure?.problem.contains("Allow the calendar in Settings first") == true)
}

@Test func aLongLetterIsReadInParts() async throws {
    // What doesn't matter here is said often enough to fill a small model.
    let long = text + "\n" + String(repeating: "Please remember to label every jumper.\n", count: 500) + "Sports day is on 12 June."
    let model = Scripted(reach: .nowhere, holds: 4096) { request in
        let part = request.about?.text ?? ""
        return .answer((part.contains("museum") ? [trip] : []) + (part.contains("Sports day") ? [found("Sports day", 12, 6)] : []))
    }
    let run = try await phone(Book(), model).start(schoolLetter, long)
    #expect(run.question?.changes.count == 2)
    #expect(await model.requests.count > 1)
}

@Test func theLetterStaysOnThePhone() {
    let cloud = World("cloud", models: [.standard: Scripted([])], mayReach: .nowhere).using(Book())
    #expect(!cloud.check(schoolLetter).isEmpty)
    #expect(phone(Book(), reads()).check(schoolLetter).isEmpty)
    // Every tool says so itself.
    #expect([today.contract, findOnCalendar.contract, addEvent.contract].allSatisfy { $0.sends == .nowhere })
}
