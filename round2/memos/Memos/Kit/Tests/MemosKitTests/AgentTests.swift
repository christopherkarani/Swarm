import Foundation
@testable import MemosKit
import Swarm
import SwarmTesting
import Testing

/// Reminders, without a phone.
private actor Reminders: TaskList {
    var added: [(memo: String, task: NewTask)] = []
    /// Adds them and then fails, as when the app is closed at the worst moment.
    var diesAfterAdding = false
    var refuses = false

    func tasks(of memo: String) -> [NewTask]? {
        let found = added.filter { $0.memo == memo }.map(\.task)
        return found.isEmpty ? nil : found
    }

    func add(_ tasks: [NewTask], of memo: String) throws {
        if refuses { throw Failure(problem: "Allow Reminders in Settings") }
        added += tasks.map { (memo, $0) }
        if diesAfterAdding { diesAfterAdding = false; throw OutcomeUnknown() }
    }

    func dieAfterAdding() { diesAfterAdding = true }
    func refuse(_ yes: Bool) { refuses = yes }
    var titles: [String] { added.map(\.task.title) }
}

/// The app without its screen: a real library in a folder of its own, and a file's text as what was said in it.
private struct App {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("memos-\(UUID().uuidString)")
    let library: MemoLibrary
    let reminders = Reminders()
    let world: World
    let model: Scripted

    init(_ model: Scripted) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.model = model
        library = try MemoLibrary(folder.appendingPathComponent("library"))
        world = World("test", models: [.standard: model]).connecting(library, to: reminders) { try String(contentsOf: $0, encoding: .utf8).replacingOccurrences(of: "#", with: "") }
    }

    func importing(_ words: String, named name: String = "New Recording", day: Int = 2) async throws -> SavedMemo {
        let file = folder.appendingPathComponent("\(name).m4a")
        try Data(words.utf8).write(to: file)
        let date = ISO8601DateFormatter().date(from: "2027-01-0\(day)T09:00:00Z")!
        return try await library.add(file, recorded: date, in: TimeZone(identifier: "UTC")!)
    }
}

private func says(_ tasks: SpokenTask...) -> Scripted.Reply { .answer(tasks) }
private let milk = SpokenTask(title: "Buy milk", when: nil, day: nil, time: nil)
private let dentist = SpokenTask(title: "Call the dentist", when: "on Monday", day: "2027-01-04", time: "09:30")

@Test func asksOnceAndAddsAllTasks() async throws {
    let app = try App(Scripted([says(milk, dentist)], reach: .nowhere))
    let memo = try await app.importing("Buy milk. Call the dentist on Monday at half past nine.")
    #expect(memo.day == "2027-01-02")

    let run = try await app.world.start(memoTasks, memo.memo)
    #expect(run.question?.changes.map(\.summary) == [
        "Adds the tasks of a voice memo to Reminders: memo \(memo.id), tasks title Buy milk, day 2027-01-04, time 09:30, title Call the dentist",
    ])
    #expect(await app.reminders.titles == [])
    #expect(await app.library.memo(memo.id)?.end == nil)

    #expect(try await app.world.approve(run).output?.outcome == .added)
    #expect(await app.reminders.titles == ["Buy milk", "Call the dentist"])
    let saved = await app.library.memo(memo.id)
    #expect(saved?.end == .added)
    #expect(saved?.tasks.count == 2)
    #expect(saved?.runs == [run.id])

    let request = try #require(await app.model.requests.first)
    #expect(request.about?.text == "Buy milk.\nCall the dentist on Monday at half past nine.")
    #expect(request.prompt.contains("Monday 2027-01-04"))
}

@Test func theSameMemoGivesItsTasksOnce() async throws {
    let app = try App(Scripted([says(milk)], reach: .nowhere))
    let first = try await app.importing("Buy milk")
    #expect(try await app.world.startAnswering(.yes, memoTasks, first.memo).output?.outcome == .added)

    // Under another name and date, and as another export with the same sound.
    let renamed = try await app.importing("Buy milk", named: "Shopping", day: 5)
    #expect(renamed.id == first.id)
    let exported = try await app.importing("#Buy milk", named: "Copy")
    #expect(exported.id != first.id)
    for memo in [renamed, exported] {
        let run = try await app.world.start(memoTasks, memo.memo)
        #expect(run.output == MemoResult(outcome: .already, tasks: [NewTask(title: "Buy milk", day: nil, time: nil, note: nil)]))
    }
    #expect(await app.reminders.titles == ["Buy milk"])
    // The model wasn't asked again.
    #expect(await app.model.requests.count == 1)
}

@Test func sayingTheSameOnAnotherDayIsANewMemo() async throws {
    let app = try App(Scripted([says(milk), says(milk)], reach: .nowhere))
    _ = try await app.world.startAnswering(.yes, memoTasks, app.importing("Buy milk").memo)
    _ = try await app.world.startAnswering(.yes, memoTasks, app.importing("#Buy milk", day: 9).memo)
    #expect(await app.reminders.titles.count == 2)
}

@Test func remindersKnowTheMemoAlsoWithoutTheLibrary() async throws {
    let app = try App(Scripted([says(milk)], reach: .nowhere))
    let memo = try await app.importing("Buy milk")
    _ = try await app.world.startAnswering(.yes, memoTasks, memo.memo)
    _ = try await app.library.remove(memo.id)
    let again = try await app.importing("Buy milk")
    #expect(try await app.world.start(memoTasks, again.memo).output?.outcome == .already)
}

@Test func aCrashWhileAddingAddsNothingTwice() async throws {
    let app = try App(Scripted([says(milk)], reach: .nowhere))
    await app.reminders.dieAfterAdding()
    let run = try await app.world.startAnswering(.yes, memoTasks, app.importing("Buy milk").memo)
    #expect(run.output?.outcome == .added)
    #expect(await app.reminders.titles == ["Buy milk"])
}

@Test func afterAFailureItCanBeTriedAgain() async throws {
    let app = try App(Scripted([says(milk), says(milk)], reach: .nowhere))
    let memo = try await app.importing("Buy milk")
    await app.reminders.refuse(true)
    let run = try await app.world.startAnswering(.yes, memoTasks, memo.memo)
    #expect(run.failure?.problem.contains("Allow Reminders in Settings") == true)
    #expect(await app.library.memo(memo.id)?.end == nil)
    await app.reminders.refuse(false)
    #expect(try await app.world.startAnswering(.yes, memoTasks, memo.memo).output?.outcome == .added)
    #expect(await app.reminders.titles == ["Buy milk"])
}

@Test func aNoAddsNothingAndIsRemembered() async throws {
    let app = try App(Scripted([says(milk)], reach: .nowhere))
    let memo = try await app.importing("Buy milk")
    _ = try await app.world.startAnswering(.no, memoTasks, memo.memo)
    #expect(await app.reminders.titles == [])
    #expect(await app.library.memo(memo.id)?.end == .declined)
}

@Test func aMemoWithoutTasksAsksNothing() async throws {
    let app = try App(Scripted([says()], reach: .nowhere))
    let memo = try await app.importing("The sea was so quiet this morning.")
    let run = try await app.world.start(memoTasks, memo.memo)
    #expect(run.output == MemoResult(outcome: .noTasks, tasks: []))
    #expect(await app.library.memo(memo.id)?.end == .noTasks)
    #expect(await app.library.memo(memo.id)?.words == "The sea was so quiet this morning.")
}

@Test func aSilentMemoDoesntReachTheModel() async throws {
    let app = try App(Scripted([], reach: .nowhere))
    #expect(try await app.world.start(memoTasks, app.importing(" \n").memo).output?.outcome == .silent)
    #expect(await app.model.requests.isEmpty)
}

/// Forty minutes of talking, for the model of an older phone.
@Test func aLongMemoIsReadInPartsAndLosesNothing() async throws {
    var said: [String] = []
    for number in 1 ... 400 {
        said.append(number % 40 == 0 ? "I have to do errand number \(number)." : "And then we walked along the river and talked about the old house for a while.")
    }
    said.append("And I have to do errand number 40.")
    let model = Scripted(reach: .nowhere, holds: 4096) { request in
        let lines = (request.about?.text ?? "").split(separator: "\n")
        // No part begins or ends inside a sentence.
        guard lines.allSatisfy({ $0.hasSuffix(".") && ($0.hasPrefix("And") || $0.hasPrefix("I have")) }) else { return .fail(.refused("A sentence was cut")) }
        return .answer(lines.filter { $0.contains("errand") }.map { SpokenTask(title: "Do errand \($0.split(separator: " ").last!)", when: nil, day: nil, time: nil) })
    }
    let app = try App(model)
    let run = try await app.world.startAnswering(.yes, memoTasks, app.importing(said.joined(separator: " ")).memo)
    #expect(run.failure == nil)
    #expect(await app.reminders.titles == (1 ... 10).map { "Do errand \($0 * 40)" })
    let parts = await app.model.requests
    #expect(parts.count > 2)
    #expect(parts.allSatisfy { $0.prompt.contains("Saturday 2027-01-02") })
}

@Test func aModelInTheCloudIsRefused() async throws {
    let app = try App(Scripted([says(milk)], reach: .internet))
    let memo = try await app.importing("Buy milk")
    await #expect(throws: Problems.self) { try await app.world.start(memoTasks, memo.memo) }
    #expect(await app.model.requests.isEmpty)
}

@Test func theLibraryOutlivesTheApp() async throws {
    let app = try App(Scripted([says(milk)], reach: .nowhere))
    let memo = try await app.importing("Buy milk")
    let run = try await app.world.startAnswering(.yes, memoTasks, memo.memo)
    let later = try MemoLibrary(app.folder.appendingPathComponent("library"))
    #expect(await later.all == app.library.all)
    #expect(try await later.remove(memo.id) == [run.id])
    #expect(await later.all.isEmpty)
    #expect(try await MemoLibrary(app.folder.appendingPathComponent("library")).all.isEmpty)
}

@Test func anEmptyFileIsRefused() async throws {
    let app = try App(Scripted([], reach: .nowhere))
    await #expect(throws: Failure.self) { try await app.importing("") }
}
