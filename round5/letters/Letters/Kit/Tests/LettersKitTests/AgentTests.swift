import Foundation
@testable import LettersKit
import Swarm
import SwarmTesting
import Testing

private let letter = """
St Mary's School
1 January 2027
Dear parents,
Year 4 visits the museum on Friday 5 February at 9.15am. Please bring lunch.
The spring disco is on 8 March.
"""

/// Names each day by what its sentence is about, as a model would.
private func namer(_ request: ModelRequest) -> Scripted.Reply {
    let sentence = request.about?["sentence"]?.text ?? ""
    return .answer([Happening(title: sentence.contains("museum") ? "Museum" : sentence.contains("disco") ? "Disco" : "Something", starts: nil)])
}

/// A calendar like the one on the phone, with real dates and notes in it.
private actor Book {
    struct Entry { var title: String, times: EventTimes, notes: String, key: String }
    private(set) var entries: [Entry] = []
    var crashes = 0
    let zone = TimeZone(identifier: "America/New_York")!

    func on(_ days: [String]) -> [SavedEvent] {
        entries.map { savedEvent(title: $0.title, start: $0.times.start, isAllDay: $0.times.isAllDay, notes: $0.notes, in: zone) }.filter { days.contains($0.day) }
    }

    func crash(_ times: Int) { crashes = times }
    func has(_ key: String) -> Bool { entries.contains { $0.key == key } }

    func add(_ event: SchoolEvent, _ key: String) throws {
        if isThere(event, in: on([event.day])) { return }
        try entries.append(Entry(title: event.title, times: eventTimes(event, in: zone), notes: eventNotes(event), key: key))
        if crashes > 0 { crashes -= 1; throw OutcomeUnknown() }
    }

    func put(_ title: String, _ event: SchoolEvent) throws { try entries.append(Entry(title: title, times: eventTimes(event, in: zone), notes: "", key: "")) }
}

private func phone(_ book: Book, _ model: Scripted? = nil, store: any RunStore = MemoryStore()) -> World {
    World("test", models: [.standard: model ?? Scripted(reach: .nowhere, holds: 4096, namer)], store: store)
        .providing(lookAtClock) { Today(day: Day(year: 2027, month: 1, day: 2), dayFirst: true) }
        .providing(whatsOn) { days in await book.on(days) }
        .providing(addEvent, happened: { _, context in await book.has(context.key) ? Nothing() : nil }) { event, context in
            try await book.add(event, context.key)
            return Nothing()
        }
}

@Test func showsEachDateAndAddsNothingBeforeAYes() async throws {
    let book = Book(), world = phone(book)
    let run = try await world.start(schoolLetter, letter)
    #expect(run.question?.changes.map(\.summary) == [
        "Adds a calendar event: title Museum, day Friday 5 February 2027, starts 09:15, letter Year 4 visits the museum on Friday 5 February at 9.15am.",
        "Adds a calendar event: title Disco, day Monday 8 March 2027, letter The spring disco is on 8 March.",
    ])
    #expect(run.question?.isComplete == true)
    #expect(await book.entries.isEmpty)

    #expect(try await world.approve(run).output == "Added 2 events to your calendar.")
    #expect(await book.entries.map(\.title) == ["Museum", "Disco"])
    let day = await book.on(["Friday 5 February 2027"])
    #expect(day.map(\.starts) == ["09:15"])
}

@Test func addsNothingAfterANo() async throws {
    let book = Book(), world = phone(book)
    let run = try await world.decline(world.start(schoolLetter, letter))
    #expect(run.failure?.saidNo == true)
    #expect(await book.entries.isEmpty)
}

@Test func addsTheSameLetterOnce() async throws {
    let book = Book()
    _ = try await phone(book).startAnswering(.yes, schoolLetter, letter)
    // The second time the model finds other words, and the photo has other line ends.
    let other = Scripted(reach: .nowhere) { _ in .answer([Happening(title: "An outing with everyone", starts: nil)]) }
    let again = try await phone(book, other).start(schoolLetter, letter.replacingOccurrences(of: " bring", with: "\nbring") + "\n")
    #expect(again.status == .done && again.output == "Nothing was added.\n2 events were already there.")
    #expect(await book.entries.count == 2)
}

@Test func addsOnceWhenTwoReadingsWaitAtTheSameTime() async throws {
    let book = Book(), world = phone(book)
    let one = try await world.start(schoolLetter, letter), two = try await world.start(schoolLetter, letter)
    try await world.approve(one)
    #expect(try await world.approve(two).status == .done)
    #expect(await book.entries.count == 2)
}

@Test func addsOnceAfterACrash() async throws {
    let book = Book(), store = MemoryStore()
    let run = try await phone(book, store: store).start(schoolLetter, letter)
    await book.crash(1)
    let cut = try await phone(book, store: store).approve(run)
    let end = cut.status == .done ? cut : try await phone(book, store: store).resume(cut)
    #expect(end.status == .done)
    #expect(await book.entries.map(\.title) == ["Museum", "Disco"])
}

@Test func addsWhatIsStillMissing() async throws {
    // One event of two was added before the calendar failed.
    let sentence = "Assembly is at 9am and the bake sale at 2pm on 5 February."
    func event(_ title: String, _ starts: String) -> SchoolEvent { SchoolEvent(title: title, day: "Friday 5 February 2027", until: nil, starts: starts, ends: nil, letter: sentence, note: nil) }
    let both = [event("Assembly", "09:00"), event("Bake sale", "14:00")]
    let first = SavedEvent(title: "Assembly", day: both[0].day, starts: "09:00", letter: sentence)
    #expect(stillMissing(both, [first]) == [both[1]])
    // The same single event, for which the model now chose the other time.
    #expect(stillMissing([both[1]], [first]).isEmpty)
}

@Test func keepsYearThreeAndYearFourApart() async throws {
    let book = Book()
    for year in [3, 4] {
        let model = Scripted(reach: .nowhere) { _ in .answer([Happening(title: "Year \(year) disco", starts: nil)]) }
        _ = try await phone(book, model).startAnswering(.yes, schoolLetter, "The year \(year) disco in the hall is on 5 February at 6pm.")
    }
    #expect(await book.entries.count == 2)
}

@Test func leavesAloneWhatWasPutInByHand() async throws {
    let book = Book()
    try await book.put("museum", SchoolEvent(title: "museum", day: "Friday 5 February 2027", until: nil, starts: nil, ends: nil, letter: "", note: nil))
    let run = try await phone(book).start(schoolLetter, letter)
    #expect(run.question?.changes.compactMap { $0.input["title"]?.text } == ["Disco"])
}

@Test(arguments: [
    ("Dear parents, thank you for a lovely term. Please send in old newspapers.", "I found no dates in this letter. Nothing was added."),
    ("", "I couldn't read this letter. Nothing was added."),
    ("| ~ 1l .. 3", "I couldn't read this letter. Nothing was added."),
    ("Thank you for coming to the fair on 3 December 2026.", "Nothing was added.\nAlready over: Thursday 3 December 2026."),
])
func addsNothingAndSaysSo(letter: String, answer: String) async throws {
    let book = Book(), model = Scripted([], reach: .nowhere)
    let run = try await phone(book, model).start(schoolLetter, letter)
    #expect(run.output == answer)
    #expect(await model.requests.isEmpty)
}

@Test func takesNoDayOrTimeFromTheModel() async throws {
    let model = Scripted(reach: .nowhere) { _ in .answer([Happening(title: "Museum on 9 April", starts: "07:45"), Happening(title: " ", starts: nil)]) }
    let run = try await phone(Book(), model).start(schoolLetter, "We visit the museum on 5 February. Lunch is at school.")
    let events = try run.question?.changes.map { try $0.input.decoded(as: SchoolEvent.self) }
    #expect(events?.map(\.day) == ["Friday 5 February 2027"])
    #expect(events?.map(\.starts) == [nil])
}

@Test func saysWhichDayTheModelLeftOut() async throws {
    let model = Scripted(reach: .nowhere) { request in
        request.about?["sentence"]?.text.contains("disco") == true ? .answer([Happening]()) : namer(request)
    }
    let run = try await phone(Book(), model).startAnswering(.yes, schoolLetter, letter)
    #expect(run.output == "Added 1 event to your calendar.\nLeft out, because nothing seems to happen then: 8 March.")
}

@Test func usesTheLettersWordsWhenTheModelDeclines() async throws {
    let model = Scripted(reach: .nowhere) { _ in .fail(.refused("no")) }
    let run = try await phone(Book(), model).start(schoolLetter, letter)
    #expect(run.question?.changes.compactMap { $0.input["title"]?.text } == ["Year 4 visits the museum on Friday 5 February at 9.15am", "The spring disco is on 8 March"])
}

@Test(.timeLimit(.minutes(1))) func readsALongLetterWithASmallModel() async throws {
    let talk = String(repeating: "We are proud of what the children have learned this term, and of how kind they are to each other. ", count: 400)
    // One paragraph without a single line end, and one without a single full stop.
    let long = letter + talk + "The sports day is on 11 June at 1pm. " + talk + "\n" + talk.replacingOccurrences(of: ".", with: " ") + "and the play is on 9 July at 6pm " + talk.replacingOccurrences(of: ".", with: " ")
    let model = Scripted(reach: .nowhere, holds: 4096, namer), book = Book()
    let run = try await phone(book, model).startAnswering(.yes, schoolLetter, long)
    #expect(run.output == "Added 4 events to your calendar.")
    #expect(await model.requests.count == 4)
    for request in await model.requests { #expect(request.about.map { $0.json.count < 3000 } == true) }
    #expect(await book.on(["Friday 11 June 2027", "Friday 9 July 2027"]).map(\.starts) == ["13:00", "18:00"])
}

@Test func placesEventsInTheTimeOfThePhone() throws {
    let zone = TimeZone(identifier: "Europe/Berlin")!
    var event = SchoolEvent(title: "Trip", day: "Sunday 28 March 2027", until: nil, starts: "09:15", ends: nil, letter: "x", note: nil)
    // The clocks change that night.
    #expect(try eventTimes(event, in: zone).start == ISO8601DateFormatter().date(from: "2027-03-28T07:15:00Z"))
    event.starts = nil
    event.until = "Tuesday 30 March 2027"
    let days = try eventTimes(event, in: zone)
    #expect(days.isAllDay && Day(days.start, in: zone) == Day(2027, 3, 28)! && Day(days.end, in: zone) == Day(2027, 3, 30)!)
    #expect(letterWords(inNotes: eventNotes(event)) == "x")
    #expect(letterWords(inNotes: "My own note") == nil)
}
