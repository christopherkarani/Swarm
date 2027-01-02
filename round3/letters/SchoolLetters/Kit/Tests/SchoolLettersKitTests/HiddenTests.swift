import Foundation
@testable import SchoolLettersKit
import Swarm
import SwarmTesting
import Testing

private actor Book: DayBook {
    var saved: [(Entry, String)] = []
    var dies = false
    func entries(on day: Day) -> [Entry] { saved.map(\.0).filter { $0.day == day } }
    func has(_ key: String, on day: Day) -> Bool { saved.contains { $0.1 == key } }
    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) throws {
        if isThere(entries(on: entry.day)) { return }
        saved.append((entry, key))
        if dies { dies = false; throw OutcomeUnknown() }
    }
    func die() { dies = true }
}

@Suite struct HiddenTests {
    private let letter = Letter(text: "Sports day is on 11 June 2027. Summer concert on 14 June at 18:30.", photo: nil)
    private let dates = [LetterDate(title: "Sports day", date: "11 June 2027", time: nil), LetterDate(title: "Summer concert", date: "14 June", time: "18:30")]
    private func world(_ book: Book, _ model: Scripted, _ store: any RunStore = MemoryStore()) -> World {
        .letters("h", model: model, store: store, calendar: book, phone: { Phone(year: 2027, month: 5, day: 1, monthFirst: false) }, reading: { _ in "" })
    }
    private func reads(_ dates: [LetterDate], _ count: Int = 1) -> Scripted { Scripted(Array(repeating: .answer(dates), count: count), reach: .nowhere) }

    @Test func rightDaysAfterAYesAndOnceForTwoReadings() async throws {
        let book = Book(), world = world(book, reads(dates, 2))
        let run = try await world.start(schoolLetter, letter)
        #expect(await book.saved.isEmpty)
        try await world.approve(run)
        #expect(await book.saved.map(\.0.day) == [Day(2027, 6, 11)!, Day(2027, 6, 14)!])
        #expect(await book.saved.map(\.0.clock?.start) == [nil, 18 * 60 + 30])
        let again = try await world.start(schoolLetter, Letter(text: letter.text! + " ", photo: nil))
        #expect(again.question == nil && again.status == .done)
        #expect(await book.saved.count == 2)
    }
    @Test func aCrashAfterSavingDoesNotAddTwice() async throws {
        let book = Book(), world = world(book, reads(dates))
        await book.die()
        var run = try await world.approve(world.start(schoolLetter, letter))
        if run.status != .done { run = try await world.resume(run) }
        #expect(run.status == .done)
        #expect(await book.saved.count == 2)
    }
    @Test func inventedDatesAndNothingReadable() async throws {
        let book = Book(), ghost = LetterDate(title: "Ghost", date: "23 September", time: nil)
        let run = try await world(book, reads([ghost])).start(schoolLetter, Letter(text: "Dear parents, thank you all for a lovely year.", photo: nil))
        #expect(run.question == nil && run.status == .done)
        let mixed = try await world(book, reads([ghost] + dates)).start(schoolLetter, letter)
        #expect(mixed.question?.changes.count == 2)
        let empty = try await world(book, reads([])).start(schoolLetter, Letter(text: " ", photo: nil))
        #expect(empty.status == .done || empty.status == .failed)
        #expect(await book.saved.isEmpty)
    }
    @Test func aLetterNeverReachesTheCloud() {
        let world = world(Book(), reads([]))
        #expect(world.check(schoolLetter).isEmpty && world.facts(schoolLetter).leaves.isEmpty)
    }
    @Test func aLongLetterFitsAnOldPhone() async throws {
        let model = Scripted(reach: .nowhere, holds: 4096) { request in .answer(request.about?.text.contains("11 June") == true ? [LetterDate(title: "Sports day", date: "11 June", time: nil)] : [LetterDate]()) }
        let text = String(repeating: "We had a lovely week with lots of reading and singing in the hall.\n", count: 500) + "Sports day is on 11 June."
        let run = try await world(Book(), model).start(schoolLetter, Letter(text: text, photo: nil))
        #expect(run.question?.changes.count == 1)
    }
}
