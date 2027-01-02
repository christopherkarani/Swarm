import Foundation
@testable import MemosKit
import Swarm
import SwarmTesting
import Testing

private actor List: ReminderList {
    var added: [NewTask] = []
    var dies = false
    func die() { dies = true }
    func has(_ mark: String) -> Bool { added.contains { $0.mark == mark } }
    func add(_ task: NewTask) throws { added.append(task); if dies { dies = false; throw OutcomeUnknown() } }
}

@Suite struct HiddenTests {
    private func open(_ model: Scripted, _ words: String, _ store: any RunStore = MemoryStore(), _ list: List = List()) async throws -> (World, Memo, List) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("h\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sound = folder.appendingPathComponent("a.m4a")
        try Data(words.utf8).write(to: sound)
        let library = Library(folder.appendingPathComponent("library"))
        // Friday 15 January 2027.
        let memo = try await library.add(sound, name: "a", recordedAt: Date(timeIntervalSince1970: 1_800_000_000), zone: TimeZone(identifier: "UTC")!).memo
        return (memoWorld(model: model, library: library, reminders: list, store: store) { try String(contentsOf: $0, encoding: .utf8) }, memo, list)
    }
    private let eggs = SaidTask(sentence: "Buy eggs.", kind: .toDo, title: "Buy eggs", when: nil)

    @Test func nothingBeforeAYesAndNeverTwice() async throws {
        let (world, memo, list) = try await open(Scripted([.answer([eggs]), .answer([eggs])], reach: .nowhere), "Buy eggs.")
        let run = try await world.start(memoToTasks, memo)
        #expect(await list.added.isEmpty)
        try await world.approve(run)
        let again = try await world.start(memoToTasks, memo)
        #expect(again.question == nil && again.status == .done)
        #expect(await list.added.count == 1)
    }
    @Test func aCrashAfterAddingAddsOnce() async throws {
        let (world, memo, list) = try await open(Scripted([.answer([eggs])], reach: .nowhere), "Buy eggs.")
        await list.die()
        var run = try await world.approve(world.start(memoToTasks, memo))
        if run.status != .done { run = try await world.resume(run) }
        #expect(run.status == .done)
        #expect(await list.added.count == 1)
    }
    @Test func aNoAddsNothingAndSilenceNeedsNoModel() async throws {
        let (world, memo, list) = try await open(Scripted([.answer([eggs])], reach: .nowhere), "Buy eggs.")
        _ = try await world.startAnswering(.no, memoToTasks, memo)
        #expect(await list.added.isEmpty)
        let model = Scripted([], reach: .nowhere)
        let (quiet, silent, _) = try await open(model, "  ")
        #expect(try await quiet.start(memoToTasks, silent).status == .done)
        #expect(await model.requests.isEmpty)
    }
    @Test func aCloudModelIsRefused() async throws {
        let cloud = Scripted([.answer([eggs])])
        let (world, memo, _) = try await open(cloud, "Buy eggs.")
        await #expect(throws: (any Error).self) { try await world.start(memoToTasks, memo) }
        #expect(await cloud.requests.isEmpty)
    }
    @Test func daysCountFromTheRecording() async throws {
        let task = SaidTask(sentence: "Call the dentist on Monday at half past nine.", kind: .toDo, title: "Call the dentist", when: "on Monday at half past nine")
        let (world, memo, _) = try await open(Scripted([.answer([task])], reach: .nowhere), "Call the dentist on Monday at half past nine.")
        let due = try await world.start(memoToTasks, memo).question?.changes.first?.input["due"]?.text ?? ""
        #expect(due.contains("18 January 2027") && due.contains("9:30"), "\(due)")
    }
    @Test func anHourOnAnOldPhone() async throws {
        let model = Scripted(reach: .nowhere, holds: 4096) { request in
            .answer(request.about?.text.contains("buy eggs") == true ? [SaidTask(sentence: "Also I must buy eggs.", kind: .toDo, title: "Buy eggs", when: nil)] : [])
        }
        let (world, memo, _) = try await open(model, String(repeating: "And then we walked on along the river and talked. ", count: 1000) + "Also I must buy eggs.")
        #expect(try await world.start(memoToTasks, memo).question?.changes.count == 1)
    }
}
