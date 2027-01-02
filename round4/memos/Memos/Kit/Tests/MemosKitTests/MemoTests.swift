import Foundation
@testable import MemosKit
import Swarm
import SwarmTesting
import Testing

/// Stands in for the Reminders app.
private actor Reminders: ReminderList {
    private(set) var tasks: [NewTask] = []
    private var lostReplies = 0
    private var refusals = 0
    /// The next ones are added, and then the app dies before it hears of it.
    func dieAfterAdding(_ count: Int = 1) { lostReplies = count }
    func refuse(after count: Int) { refusals = count }
    func clear() { tasks = [] }
    func has(_ mark: String) -> Bool { tasks.contains { $0.mark == mark } }
    func add(_ task: NewTask) throws {
        if refusals > 0 {
            refusals -= 1
            if refusals == 0 { throw Failure(problem: "Reminders is full") }
        }
        tasks.append(task)
        if lostReplies > 0 { lostReplies -= 1; throw OutcomeUnknown() }
    }
    var titles: [String] { tasks.map(\.title) }
}

private actor Count { private(set) var number = 0; func up() { number += 1 } }

/// One phone: its folder, its Reminders and what its ears hear. `world` can be made again, as when the app is opened again.
private struct Phone {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memos-\(UUID().uuidString)")
    let reminders = Reminders()
    let heard = Count()
    var words: String
    var model: Scripted

    init(_ words: String, _ model: Scripted) { self.words = words; self.model = model }

    /// A new library and store each time, which read what is on disk.
    func opened() throws -> (library: Library, world: World) {
        let library = Library(folder.appendingPathComponent("memos"))
        let store = try FileStore(folder.appendingPathComponent("runs"))
        let world = memoWorld(model: model, library: library, reminders: reminders, store: store) { [words, heard] _ in
            await heard.up()
            return words
        }
        return (library, world)
    }

    func sound(_ text: String = "sound", _ name: String = "a.m4a") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    func memo(_ library: Library) async throws -> Memo {
        try await library.add(sound(), name: "Memo", recordedAt: wednesday.recordedAt, zone: TimeZone(identifier: "Europe/Paris")!).memo
    }
}

private let words = "Okay. I have to call Kim on Friday at 3. And we need to buy paint. Yesterday I walked along the river."
private let call = SaidTask(sentence: "I have to call Kim on Friday at 3.", kind: .toDo, title: "Call Kim", when: "on Friday at 3")
private let paint = SaidTask(sentence: "And we need to buy paint.", kind: .toDo, title: "buy paint.", when: nil)
private func onPhone(_ replies: [SaidTask]...) -> Scripted { Scripted(replies.map { .answer($0) }, reach: .nowhere, holds: 4096) }

@Suite struct MemoTests {
    @Test func listsTheTasksForAYesAndThenAddsThem() async throws {
        let phone = Phone(words, onPhone([call, paint])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        let run = try await world.start(memoToTasks, memo)
        #expect(run.question?.changes.map(\.summary) == [
            "Adds a task to Reminders: title Call Kim, due Friday 8 January 2027 at 15:00, said on Friday at 3, from Voice memo of Wednesday 6 January 2027 at 10:00, \(memo.id)-1",
            "Adds a task to Reminders: title Buy paint, from Voice memo of Wednesday 6 January 2027 at 10:00, \(memo.id)-2",
        ])
        #expect(await phone.reminders.tasks.isEmpty)
        #expect(try await world.approve(run).output == "Added 2 tasks to Reminders.")
        #expect(await phone.reminders.titles == ["Call Kim", "Buy paint"])
        #expect(await phone.reminders.tasks[0].dueParts == DateComponents(year: 2027, month: 1, day: 8, hour: 15, minute: 0))
    }

    @Test func aNoAddsNothingAndAsksAgainLater() async throws {
        let phone = Phone(words, onPhone([call])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        let run = try await world.decline(world.start(memoToTasks, memo))
        #expect(run.failure?.saidNo == true)
        #expect(await phone.reminders.tasks.isEmpty)
        // The script has one reply: the second time neither the ears nor the model are needed.
        let again = try await world.start(memoToTasks, memo)
        #expect(again.question?.changes.count == 1)
        #expect(await phone.heard.number == 1)
        #expect(await phone.reminders.tasks.isEmpty)
    }

    @Test func theSameMemoNeverGivesItsTasksTwice() async throws {
        // The model words it differently the second time. It isn't even asked.
        let other = SaidTask(sentence: paint.sentence, kind: .toDo, title: "Get some paint", when: nil)
        let phone = Phone(words, onPhone([call, paint], [other])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        try await world.approve(world.start(memoToTasks, memo))
        // Brought in again under another name and date, in an app that was opened again.
        let (later, newWorld) = try phone.opened()
        let same = try await later.add(phone.sound("sound", "copy.m4a"), name: "Copy", recordedAt: Date(), zone: .gmt).memo
        #expect(same == memo)
        #expect(try await newWorld.start(memoToTasks, same).output == "The tasks in this memo were already added.")
        // Nor after the person deleted the reminders, or deleted the memo and brought it in again.
        await phone.reminders.clear()
        #expect(try await newWorld.start(memoToTasks, same).output == "The tasks in this memo were already added.")
        try await later.forgetTasks(memo.id)
        try await later.delete(memo.id)
        #expect(try await later.list().isEmpty)
        let back = try await later.add(phone.sound(), name: "Back", recordedAt: Date()).memo
        #expect(try await newWorld.start(memoToTasks, back).output == "The tasks in this memo were already added.")
        #expect(await phone.reminders.tasks.isEmpty)
    }

    @Test func aCrashWhileAddingAddsNothingTwice() async throws {
        let phone = Phone(words, onPhone([call, paint])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        let asked = try await world.start(memoToTasks, memo)
        await phone.reminders.dieAfterAdding()
        _ = try? await world.approve(asked)
        let (_, newWorld) = try phone.opened()
        #expect(try await newWorld.resume(asked).output == "Added 2 tasks to Reminders.")
        #expect(await phone.reminders.titles == ["Call Kim", "Buy paint"])
    }

    @Test func aNewRunAfterAMistakeAddsOnlyTheRest() async throws {
        let phone = Phone(words, onPhone([call, paint])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        await phone.reminders.refuse(after: 2)
        let run = try await world.approve(world.start(memoToTasks, memo))
        #expect(run.failure?.problem.contains("Reminders is full") == true)
        #expect(await phone.reminders.titles == ["Call Kim"])
        let next = try await world.start(memoToTasks, memo)
        #expect(next.question?.changes.count == 1)
        #expect(try await world.approve(next).output == "Added 1 task to Reminders.")
        #expect(await phone.reminders.titles == ["Call Kim", "Buy paint"])
    }

    @Test func twoOpenQuestionsAboutOneMemoAddOnce() async throws {
        let phone = Phone(words, onPhone([call, paint])), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        let first = try await world.start(memoToTasks, memo), second = try await world.start(memoToTasks, memo)
        try await world.approve(first)
        try await world.approve(second)
        #expect(await phone.reminders.titles == ["Call Kim", "Buy paint"])
    }

    @Test(arguments: ["", " \n", "…"]) func aMemoWithoutWordsSaysSo(silence: String) async throws {
        let phone = Phone(silence, onPhone()), (library, world) = try phone.opened()
        let run = try await world.start(memoToTasks, phone.memo(library))
        #expect(run.output == "No words were heard in this memo, so nothing was added.")
        #expect(await phone.model.requests.isEmpty)
        #expect(await phone.reminders.tasks.isEmpty)
    }

    @Test func aMemoWithoutTasksSaysSo() async throws {
        let walk = SaidTask(sentence: "Yesterday I walked along the river.", kind: .alreadyDone, title: "Walk along the river", when: nil)
        for model in [onPhone([]), onPhone([walk])] {
            let phone = Phone(words, model), (library, world) = try phone.opened()
            #expect(try await world.start(memoToTasks, phone.memo(library)).output == "There are no tasks in this memo, so nothing was added.")
            #expect(await phone.reminders.tasks.isEmpty)
        }
    }

    @Test func leavesOutWhatNobodySaid() {
        let invented = SaidTask(sentence: "Remember to water the plants.", kind: .toDo, title: "Water the plants", when: nil)
        var wrongDay = paint
        wrongDay.when = "2027-01-09"
        let tasks = tidyTasks([invented, wrongDay, call, call], words, wednesday)
        #expect(tasks.map(\.title) == ["Buy paint", "Call Kim"])
        #expect(tasks.map(\.due) == [nil, "Friday 8 January 2027 at 15:00"])
        #expect(tasks.map(\.said) == [nil, "on Friday at 3"])
        #expect(Set(tasks.map(\.mark)).count == 2)
    }

    @Test func anHourLongMemoFitsAnOlderPhone() async throws {
        // About 9,000 words, with a task in every 30th sentence.
        let sentences = (1 ... 900).map { $0 % 30 == 0 ? "I have to phone person\($0) on Friday at 4." : "Then we talked about the weather and the garden again." }
        let model = Scripted(reach: .nowhere, holds: 4096) { request in
            let found = (request.about?.text ?? "").components(separatedBy: ". ").filter { $0.contains("phone") }
            return .answer(found.map { sentence in
                let name = sentence.split(separator: " ").first { $0.hasPrefix("person") }!
                return SaidTask(sentence: sentence, kind: .toDo, title: "Phone \(name)", when: "on Friday at 4")
            })
        }
        let phone = Phone(sentences.joined(separator: " "), model), (library, world) = try phone.opened()
        let run = try await world.start(memoToTasks, phone.memo(library))
        #expect(run.question?.changes.count == 30)
        try await world.approve(run)
        let tasks = await phone.reminders.tasks
        #expect(tasks.map(\.title) == (1 ... 30).map { "Phone person\($0 * 30)" })
        #expect(tasks.allSatisfy { $0.due == "Friday 8 January 2027 at 16:00" })
        let sizes = await model.requests.map { $0.about?.text.utf8.count ?? 0 }
        // Three and a half letters are about one token, and the reply needs room too.
        #expect(sizes.count > 5 && sizes.allSatisfy { $0 < 3000 * 7 / 2 }, "\(sizes)")
    }

    @Test func refusesACloudModel() async throws {
        let cloud = Scripted([.answer([call])]), phone = Phone(words, cloud), (library, world) = try phone.opened()
        let memo = try await phone.memo(library)
        await #expect(throws: Problems.self) { try await world.start(memoToTasks, memo) }
        #expect(await cloud.requests.isEmpty)
        #expect(await phone.heard.number == 0)
        // Also in a World that someone sets up without that rule: what was said carries its own.
        #expect(!World("other", models: [.standard: cloud]).check(memoToTasks).isEmpty)
    }

    @Test func nothingLeavesThePhone() throws {
        let (_, world) = try Phone(words, onPhone()).opened(), facts = world.facts(memoToTasks)
        #expect(world.check(memoToTasks).isEmpty)
        #expect(facts.leaves.isEmpty)
        #expect(facts.changes == ["add_task", "keep_tasks"])
        #expect(facts.fixedTokens < 1000)
    }

    @Test func aDamagedListIsNotTakenForAnEmptyOne() async throws {
        let phone = Phone(words, onPhone()), (library, _) = try phone.opened()
        _ = try await phone.memo(library)
        try Data("{".utf8).write(to: phone.folder.appendingPathComponent("memos/memos.json"))
        let (damaged, _) = try phone.opened()
        await #expect(throws: (any Error).self) { try await damaged.list() }
    }
}
