import Foundation
@testable import SchoolLettersKit
import Swarm
import SwarmTesting
import Testing

/// A calendar in memory that behaves as the phone's does.
private actor FakeCalendar: DayBook {
    private(set) var saved: [(entry: Entry, key: String)] = []
    var diesAfterSaving = false
    init(_ entries: [Entry] = []) { saved = entries.map { ($0, "by hand") } }
    func entries(on day: Day) -> [Entry] { saved.map(\.entry).filter { $0.day == day } }
    func has(_ key: String, on day: Day) -> Bool { saved.contains { $0.key == key && $0.entry.day == day } }
    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) throws {
        if isThere(entries(on: entry.day)) { return }
        saved.append((entry, key))
        if diesAfterSaving { diesAfterSaving = false; throw OutcomeUnknown() }
    }

    func dieAfterSaving() { diesAfterSaving = true }
    var lines: [String] { saved.map { "\($0.entry.title), \($0.entry.day.written)\($0.entry.clock.map { ", \($0.written)" } ?? "")" } }
}

private let today = Phone(year: 2027, month: 1, day: 2, monthFirst: false)
private let text = """
    Dear parents,
    Year 4 visits the museum on Friday 12 March. The coach leaves at 9.15am and is back by 3pm.
    Please return the slip by 5 March.
    """
private let trip = LetterDate(title: "Year 4 museum trip", date: "Friday 12 March", time: "9.15am")
private let slip = LetterDate(title: "Return the museum slip", date: "5 March", time: nil)

private func world(_ model: Scripted, _ calendar: FakeCalendar = FakeCalendar(), store: any RunStore = MemoryStore(), photo: String = "") -> World {
    .letters("test", model: model, store: store, calendar: calendar, phone: { today }, reading: { _ in photo })
}
private func scripted(_ found: [LetterDate]...) -> Scripted { Scripted(found.map { .answer($0) }, reach: .nowhere, holds: 4096) }

@Test func asksWithEachDateAndThenAddsThem() async throws {
    let calendar = FakeCalendar(), world = world(scripted([trip, slip]), calendar)
    let run = try await world.start(schoolLetter, Letter(text: text, photo: nil))
    #expect(run.question?.changes.map(\.summary) == [
        "Adds to your calendar: title Return the museum slip, day Friday 5 March 2027, letter Please return the slip by 5 March.",
        "Adds to your calendar: title Year 4 museum trip, day Friday 12 March 2027, time 09:15, letter Year 4 visits the museum on Friday 12 March.",
    ])
    #expect(await calendar.saved.isEmpty)
    #expect(try await world.approve(run).output == "Added 2 dates to your calendar.")
    #expect(await calendar.lines == ["Return the museum slip, Friday 5 March 2027", "Year 4 museum trip, Friday 12 March 2027, 09:15"])
}

@Test func aNoAddsNothing() async throws {
    let calendar = FakeCalendar(), world = world(scripted([trip]), calendar)
    let run = try await world.decline(world.start(schoolLetter, Letter(text: text, photo: nil)))
    #expect(run.failure?.saidNo == true)
    #expect(await calendar.saved.isEmpty)
}

@Test func datesThatTheModelMadeUpAreNotOffered() async throws {
    let made = [LetterDate(title: "Summer party", date: "19 June", time: nil), LetterDate(title: "Meeting", date: "2027-03-13", time: nil), LetterDate(title: "Something", date: "soon", time: nil)]
    let wrongTime = LetterDate(title: "Year 4 museum trip", date: "Friday 12 March", time: "11:45")
    let run = try await world(scripted(made + [wrongTime])).start(schoolLetter, Letter(text: text, photo: nil))
    #expect(run.question?.changes.count == 1)
    #expect(run.question?.changes.first?.summary.contains("12 March 2027") == true)
    #expect(run.question?.changes.first?.summary.contains("time") == false)

    let none = try await world(scripted(made)).start(schoolLetter, Letter(text: text, photo: nil))
    #expect(none.status == .done)
    #expect(none.output == "I found no event to add in this letter, so nothing was added. Also in the letter, and not added: Friday 5 March 2027, Friday 12 March 2027.")
}

@Test func withoutDatesTheModelIsNotEvenAsked() async throws {
    let model = scripted(), calendar = FakeCalendar()
    let run = try await world(model, calendar).start(schoolLetter, Letter(text: "Dear parents, please label all jumpers. See you next Friday!", photo: nil))
    #expect(run.output == "I found no date with a day and a month in this letter, so nothing was added. Look up yourself which day this is: “next Friday”.")
    #expect(await model.requests.isEmpty)
    #expect(await calendar.saved.isEmpty)
}

@Test func nothingReadableSaysSo() async throws {
    for (letter, seen) in [(Letter(text: nil, photo: Image(Data([1]))), " \n"), (Letter(text: "  ", photo: nil), ""), (Letter(text: nil, photo: nil), ""), (Letter(text: nil, photo: Image(Data([1]))), "~ .")] {
        #expect(try await world(scripted(), photo: seen).start(schoolLetter, letter).output == nothingToRead)
    }
}

@Test func readsAPhoto() async throws {
    let world = world(scripted([trip]), photo: text)
    #expect(try await world.start(schoolLetter, Letter(text: nil, photo: Image(Data([1])))).question?.changes.count == 1)
}

@Test func theSameLetterAgainAddsNothing() async throws {
    let calendar = FakeCalendar()
    // The model names things differently the second time, and the photo is read a little differently.
    let other = [LetterDate(title: "Excursion", date: "12 March", time: "9.15am"), LetterDate(title: "Deadline", date: "5 March", time: nil)]
    #expect(try await world(scripted([trip, slip]), calendar).startAnswering(.yes, schoolLetter, Letter(text: text, photo: nil)).status == .done)
    let again = try await world(scripted(other), calendar, photo: text.replacingOccurrences(of: "visits the", with: "visits tne")).start(schoolLetter, Letter(text: nil, photo: Image(Data([1]))))
    #expect(again.output == "All 2 dates are already on your calendar, so nothing was added.")
    #expect(await calendar.saved.count == 2)
}

@Test func twoOpenQuestionsAddItOnce() async throws {
    let calendar = FakeCalendar(), first = world(scripted([trip]), calendar), second = world(scripted([trip]), calendar)
    let a = try await first.start(schoolLetter, Letter(text: text, photo: nil)), b = try await second.start(schoolLetter, Letter(text: text, photo: nil))
    _ = try await first.approve(a)
    _ = try await second.approve(b)
    #expect(await calendar.saved.count == 1)
}

@Test func aSaveThatWasCutOffIsLookedUp() async throws {
    let calendar = FakeCalendar(), world = world(scripted([trip, slip]), calendar)
    await calendar.dieAfterSaving()
    let run = try await world.startAnswering(.yes, schoolLetter, Letter(text: text, photo: nil))
    #expect(run.output == "Added 2 dates to your calendar.")
    #expect(await calendar.saved.count == 2)
}

/// The run as it is stored when the app dies after so many events.
private func cutOff(_ run: SavedRun, after length: Int) throws -> SavedRun {
    var fields = try JSONDecoder().decode([String: Value].self, from: JSONEncoder().encode(run))
    guard case .list(let events)? = fields["events"] else { throw Failure(problem: "No events") }
    fields["events"] = .list(Array(events.prefix(length)))
    return try JSONDecoder().decode(SavedRun.self, from: JSONEncoder().encode(fields))
}

/// Cuts the run off after each thing it saved, and goes on with the files that are left, as the app does when it opens again.
@Test func aCrashAnywhereAddsNothingTwice() async throws {
    let done = FakeCalendar()
    let full = try await world(scripted([trip, slip]), done).startAnswering(.yes, schoolLetter, Letter(text: text, photo: nil))
    let all = await done.saved
    #expect(full.events.count > 10)
    for length in 1 ..< full.events.count {
        let cut = Array(full.events.prefix(length))
        let finished = cut.count { if case .returned(_, _, true) = $0.fact { true } else { false } }
        let isSaving = if case .began? = cut.last?.fact { true } else { false }
        for wasSaved in isSaving ? [true, false] : [false] {
            let calendar = FakeCalendar(), store = MemoryStore(), world = world(scripted([trip, slip]), calendar, store: store)
            for one in all.prefix(finished + (wasSaved ? 1 : 0)) { try await calendar.add(one.entry, key: one.key) { _ in false } }
            let saved = try cutOff(full.saved, after: length)
            try await store.create(saved)
            var run = try await #require(world.load(saved.id, of: schoolLetter))
            run = try await world.resume(run)
            while run.status == .waiting {
                #expect(run.question?.kind == .approve)
                run = try await world.approve(run)
            }
            #expect(run.status == .done, "cut after \(length)")
            #expect(await calendar.lines.sorted() == all.map { "\($0.entry.title), \($0.entry.day.written)\($0.entry.clock.map { ", \($0.written)" } ?? "")" }.sorted(), "cut after \(length)")
        }
    }
}

@Test func aLongLetterWorksWithASmallModel() async throws {
    let filler = "We are delighted with how hard the children have been working this term, and thank everyone who helped in the library and the garden. "
    let days = ["4 February", "11 February", "4 March", "18 March", "22 April", "6 May", "10 June", "1 July"]
    let letter = days.map { String(repeating: filler, count: 14) + "\nThe class \($0.split(separator: " ")[1]) outing is on \($0) at 10am.\n" }.joined(separator: "\n")
    #expect(letter.count > 14_000)
    let model = Scripted(reach: .nowhere, holds: 4096) { request in
        let part = request.about?.text ?? ""
        return .answer(days.filter { part.contains("on \($0) at") }.map { LetterDate(title: "Outing \($0)", date: $0, time: "10am") })
    }
    let run = try await world(model).start(schoolLetter, Letter(text: letter, photo: nil))
    #expect(run.question?.changes.count == 8)
    #expect(await model.requests.count > 1)
    #expect(await model.requests.allSatisfy { ($0.about?.text.count ?? 0) < 4096 * 3 })
}

@Test func nothingLeavesThePhone() async throws {
    let world = world(scripted([trip]))
    #expect(try await world.start(schoolLetter, Letter(text: text, photo: nil)).question?.changes.allSatisfy { !$0.leaves } == true)
    // With a cloud model the agent doesn't even start.
    let cloud = World.letters("cloud", model: Scripted([.answer([trip])]), store: MemoryStore(), calendar: FakeCalendar(), phone: { today }, reading: { _ in "" })
    await #expect(throws: (any Error).self) { _ = try await cloud.start(schoolLetter, Letter(text: text, photo: nil)) }
}
