import Foundation
@testable import MemosKit
import Swarm
import SwarmTesting
import Testing

/// Saturday 2 January 2027, 14:00 in Nairobi.
let saturday = Date(timeIntervalSince1970: 1_798_887_600)
let nairobi = "Africa/Nairobi"
private let memo = Memo(code: "a1", file: "a1.m4a", recordedAt: saturday, timeZone: nairobi)
private let words = "Right. Call Kim tomorrow at nine. And we need milk, so buy some. The film was great."
private let found = [
    SpokenTask(title: "Call Kim", said: "Call Kim tomorrow at nine", when: "tomorrow at nine"),
    SpokenTask(title: "Buy milk", said: "we need milk, so buy some", when: nil),
]

private actor FakeReminders: RemindersList {
    enum Trouble { case none, failsBefore, diesBefore, diesAfter, failsAfter }
    struct Broken: Error {}
    private(set) var lists: [TodoList] = []
    var trouble: Trouble
    init(_ trouble: Trouble = .none) { self.trouble = trouble }
    func set(_ trouble: Trouble) { self.trouble = trouble }
    func deleteAll() { lists = [] }
    func count(ofMemo code: String) -> Int { lists.filter { $0.code == code }.map(\.tasks.count).reduce(0, +) }
    func add(_ list: TodoList) throws {
        if trouble == .failsBefore { throw Broken() }
        if trouble == .diesBefore { throw OutcomeUnknown() }
        lists.append(list)
        if trouble == .diesAfter { throw OutcomeUnknown() }
        if trouble == .failsAfter { throw Broken() }
    }
}

/// A phone: what stays when the app is closed.
private struct Phone {
    let store = MemoryStore()
    let reminders: FakeReminders
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/added.json")
    init(_ trouble: FakeReminders.Trouble = .none) { reminders = FakeReminders(trouble) }

    /// The app as it is after each start.
    func open(_ model: Scripted = phoneModel([.answer(found)]), words text: String = words) -> World {
        memoWorld("test", model: model, store: store, reminders: OnceOnly(reminders, remembering: file)) { _ in text }
    }
}

private func phoneModel(_ replies: [Scripted.Reply]) -> Scripted { Scripted(replies, reach: .nowhere, holds: 4096) }

@Suite struct AgentTests {
    @Test func listsTheTasksAndAddsThemAfterAYes() async throws {
        let phone = Phone(), world = phone.open()
        let run = try await world.start(memoTasks, memo)
        #expect(run.question?.changes.map(\.summary) == ["Adds to Reminders: tasks task Call Kim, when Sun 3 Jan 2027, 09:00, task Buy milk, memo Sat 2 Jan 2027, 14:00, code a1"])
        #expect(await phone.reminders.lists.isEmpty)
        #expect(try await world.approve(run).output?.message == "Added 2 tasks to Reminders.")
        #expect(await phone.reminders.lists.map(\.tasks) == [[Todo(task: "Call Kim", when: "Sun 3 Jan 2027, 09:00"), Todo(task: "Buy milk", when: nil)]])
    }

    @Test func addsNothingAfterANo() async throws {
        let phone = Phone()
        let run = try await phone.open().startAnswering(.no, memoTasks, memo)
        #expect(run.failure?.saidNo == true)
        #expect(await phone.reminders.lists.isEmpty)
        // The person can think again.
        #expect(try await phone.open().startAnswering(.yes, memoTasks, memo).output?.kind == .added)
    }

    @Test func theSameMemoAddsNothingAgain() async throws {
        let phone = Phone()
        _ = try await phone.open().startAnswering(.yes, memoTasks, memo)
        // Also when its reminders were deleted, and it is imported with another date.
        await phone.reminders.deleteAll()
        var again = memo
        again.recordedAt += 86400
        let model = phoneModel([.answer([SpokenTask(title: "Phone Kim", said: "Call Kim tomorrow", when: nil)])])
        let run = try await phone.open(model).startAnswering(.yes, memoTasks, again)
        #expect(run.output?.kind == .alreadyAdded)
        #expect(await model.requests.isEmpty)
        #expect(await phone.reminders.lists.isEmpty)
    }

    @Test func twoOpenQuestionsForOneMemoAddOnce() async throws {
        let phone = Phone(), world = phone.open(phoneModel([.answer(found), .answer(found)]))
        let one = try await world.start(memoTasks, memo), two = try await world.start(memoTasks, memo)
        async let first = world.approve(one)
        async let second = world.approve(two)
        let kinds = try await Set([first.output?.kind, second.output?.kind])
        #expect(kinds == [.added, .alreadyAdded])
        #expect(await phone.reminders.lists.count == 1)
    }

    @Test(arguments: [true, false]) func aCrashWhileAddingAddsOnce(wasAdded: Bool) async throws {
        let phone = Phone(wasAdded ? .diesAfter : .diesBefore)
        let run = try await phone.open().start(memoTasks, memo)
        // The stand-in for a crash: adding never comes back, and the app is opened again.
        let stop = StopSignal()
        let dying = phone.open().watching { _, events in
            if events.contains(where: { if case .began = $0.fact { true } else { false } }) { stop.stop("Crashed", within: 3) }
        }.stopping(on: stop)
        #expect(try await dying.approve(run).status != .done)
        await phone.reminders.set(.none)
        let after = try await phone.open().resume(run)
        #expect(after.output == Outcome(kind: .added, count: 2))
        #expect(await phone.reminders.lists.count == 1)
    }

    @Test func aFailureThatAddedNothingCanBeTriedAgain() async throws {
        let phone = Phone(.failsBefore)
        #expect(try await phone.open().startAnswering(.yes, memoTasks, memo).status == .failed)
        await phone.reminders.set(.none)
        #expect(try await phone.open().startAnswering(.yes, memoTasks, memo).output?.kind == .added)
        #expect(await phone.reminders.lists.count == 1)
    }

    @Test func anErrorAfterAddingIsNotAFailure() async throws {
        let phone = Phone(.failsAfter)
        #expect(try await phone.open().startAnswering(.yes, memoTasks, memo).output?.kind == .added)
        #expect(await phone.reminders.lists.count == 1)
    }

    @Test(arguments: ["", " \n ", "..."]) func saysThatThereAreNoWords(text: String) async throws {
        let model = phoneModel([])
        #expect(try await Phone().open(model, words: text).start(memoTasks, memo).output?.message == "There are no words in this memo.")
        #expect(await model.requests.isEmpty)
    }

    @Test func saysThatThereAreNoTasks() async throws {
        #expect(try await Phone().open(phoneModel([.answer([SpokenTask]())])).start(memoTasks, memo).output?.message == "There are no tasks in this memo.")
        // A task that nobody said isn't one.
        let invented = [SpokenTask(title: "Water the plants", said: "Don't forget to water our plants", when: nil)]
        #expect(try await Phone().open(phoneModel([.answer(invented)])).start(memoTasks, memo).output?.kind == .noTasks)
    }

    @Test func readsAnHourOnASmallModel() async throws {
        // About 9,000 words, without a single line break.
        let hour = (1 ... 1000).map { $0 % 100 == 0 ? "Call person\($0) tomorrow at nine." : "The weather was mild and we talked for long." }.joined(separator: " ")
        #expect(hour.split(separator: " ").count > 8500)
        let model = Scripted(reach: .nowhere, holds: 4096) { request in
            let calls = (request.about?.text ?? "").split(separator: " ").filter { $0.hasPrefix("person") }
            return .answer(calls.map { SpokenTask(title: "Call \($0)", said: "Call \($0) tomorrow at nine.", when: "tomorrow at nine") })
        }
        let phone = Phone()
        let run = try await phone.open(model, words: hour).startAnswering(.yes, memoTasks, memo)
        #expect(run.output == Outcome(kind: .added, count: 10))
        #expect(await phone.reminders.lists.first?.tasks.map(\.task) == (1 ... 10).map { "Call person\($0 * 100)" })
        #expect(await model.requests.count > 3)
    }

    @Test func refusesACloudModel() async throws {
        let cloud = Scripted([.answer(found)]), world = Phone().open(cloud)
        #expect(!world.check(memoTasks).isEmpty)
        await #expect(throws: Problems.self) { try await world.start(memoTasks, memo) }
        #expect(await cloud.requests.isEmpty)
        #expect(Phone().open().check(memoTasks).isEmpty)
    }
}

@Suite struct TodoTests {
    @Test func leavesOutWhatWasSaidTwice() {
        let twice = found + [SpokenTask(title: "buy milk!", said: "buy some milk", when: nil)]
        #expect(todos(twice, words, memo).count == 2)
    }

    @Test func aTimeThatNobodySaidIsLeftOut() {
        #expect(todos([SpokenTask(title: "Buy milk", said: "we need milk", when: "Friday at ten")], words, memo) == [Todo(task: "Buy milk", when: nil)])
        // The model may write a number in its own way.
        #expect(todos([SpokenTask(title: "Call Kim", said: "call Kim tomorrow", when: "tomorrow at 9")], words, memo).first?.when == "Sun 3 Jan 2027, 09:00")
    }

    @Test func wordsThatAreNoDateStayReadable() {
        #expect(todos([SpokenTask(title: "Paint the fence", said: "paint the fence after Easter", when: "after Easter")], "Paint the fence after Easter.", memo) == [Todo(task: "Paint the fence (after Easter)", when: nil)])
    }
}

@Suite struct WhenTests {
    @Test(arguments: [
        ("tomorrow at nine", "Sun 3 Jan 2027, 09:00"), ("tomorrow at 9.30 p.m.", "Sun 3 Jan 2027, 21:30"), ("Tomorrow, 9am", "Sun 3 Jan 2027, 09:00"),
        ("today", "Sat 2 Jan 2027"), ("tonight", "Sat 2 Jan 2027, 20:00"), ("tonight at nine", "Sat 2 Jan 2027, 21:00"), ("tonight at one", "Sun 3 Jan 2027, 01:00"),
        ("at three", "Sat 2 Jan 2027, 15:00"), ("at nine", "Sat 2 Jan 2027, 21:00"), ("at 1 pm", "Sun 3 Jan 2027, 13:00"), ("at one", "Sun 3 Jan 2027, 13:00"),
        ("the day after tomorrow", "Mon 4 Jan 2027"), ("in two days", "Mon 4 Jan 2027"), ("in a week", "Sat 9 Jan 2027"), ("in a couple of weeks", "Sat 16 Jan 2027"),
        ("in two hours", "Sat 2 Jan 2027, 16:00"), ("in half an hour", "Sat 2 Jan 2027, 14:30"), ("three days from now", "Tue 5 Jan 2027"),
        ("on Friday", "Fri 8 Jan 2027"), ("Saturday", "Sat 9 Jan 2027"), ("this Saturday", "Sat 2 Jan 2027"), ("Monday morning", "Mon 4 Jan 2027, 09:00"),
        ("next Monday", "Mon 4 Jan 2027"), ("next week", "Mon 4 Jan 2027"), ("Friday next week", "Fri 8 Jan 2027"), ("next week on Friday at noon", "Fri 8 Jan 2027, 12:00"),
        ("half past nine on Monday", "Mon 4 Jan 2027, 09:30"), ("tomorrow at quarter to five", "Sun 3 Jan 2027, 16:45"), ("tomorrow at quarter to one", "Sun 3 Jan 2027, 12:45"),
        ("tomorrow at nine thirty", "Sun 3 Jan 2027, 09:30"), ("tomorrow evening at seven", "Sun 3 Jan 2027, 19:00"), ("tomorrow at 17:15", "Sun 3 Jan 2027, 17:15"),
        ("on the twenty-fifth of January", "Mon 25 Jan 2027"), ("January 1st", "Sat 1 Jan 2028"), ("5 March 2027 at ten o'clock", "Fri 5 Mar 2027, 10:00"),
        ("the 31st", "Sun 31 Jan 2027"), ("by the first", "Mon 1 Feb 2027"), ("tomorrow at twelve", "Sun 3 Jan 2027, 12:00"), ("in the morning", "Sun 3 Jan 2027, 09:00"),
    ]) func countsFromTheRecording(said: String, due: String) {
        let read = When.read(said, from: saturday, in: TimeZone(identifier: nairobi)!)
        #expect(read.due?.text == due)
        #expect(read.isWhole)
    }

    @Test func saysWhatItDoesNotUnderstand() {
        let zone = TimeZone(identifier: nairobi)!
        #expect(When.read("after Easter", from: saturday, in: zone) == (nil, false))
        #expect(When.read("every Monday", from: saturday, in: zone) == (Due(year: 2027, month: 1, day: 4), false))
        #expect(When.read("in an hour and a half", from: saturday, in: zone).isWhole == false)
    }

    @Test func usesThePlaceOfTheRecording() {
        // It is still Friday evening in Los Angeles at 04:00 UTC.
        let night = Date(timeIntervalSince1970: 1_798_862_400)
        #expect(When.read("tomorrow", from: night, in: TimeZone(identifier: "America/Los_Angeles")!).due?.text == "Sat 2 Jan 2027")
        #expect(When.read("tomorrow", from: night, in: TimeZone(identifier: nairobi)!).due?.text == "Sun 3 Jan 2027")
    }

    @Test(arguments: ["Sun 3 Jan 2027, 09:05", "Mon 31 May 2027"]) func aDueDateIsReadBack(text: String) { #expect(Due(text)?.text == text) }
}

@Suite struct LibraryTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func keepsOneCopyWithItsFirstDate() async throws {
        let library = Library(folder), recording = try library.newRecording(at: saturday)
        try Data("sound".utf8).write(to: recording)
        #expect(library.recordings().map(\.began) == [saturday])
        let one = try await library.add(recording, code: "a1", recordedAt: saturday)
        let two = try await library.add(recording, code: "a1", recordedAt: saturday + 60)
        #expect(one == two)
        #expect(try await Library(folder).all() == [one])
        #expect(try Data(contentsOf: library.sound(of: one)) == Data("sound".utf8))
        try await library.setRecorded("a1", saturday - 60)
        #expect(try await library.all().first?.recordedAt == saturday - 60)
        try await library.remove(one)
        #expect(try await library.all().isEmpty)
    }
}
