import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model as on an older phone, and a list that isn't
/// the person's. Only the last one uses Reminders: it asks for access, and takes away what it added.
let checks: [DeviceCheck] = [
    DeviceCheck("finds two tasks and asks") {
        let (world, memo, list) = try await trial(twoTasks)
        let changes = try await world.start(memoToTasks, memo).question?.changes.map(\.summary) ?? []
        let isRight = changes.count == 2 && changes.contains { $0.contains("Kim") && $0.contains("Friday 8 January 2027 at 15:00") }
        guard isRight else { throw Failure(problem: "It asked: \(changes)") }
        return await list.tasks.isEmpty
    },
    DeviceCheck("adds them once") {
        let (world, memo, list) = try await trial(twoTasks)
        try await world.approve(world.start(memoToTasks, memo))
        let again = try await world.start(memoToTasks, memo)
        let count = await list.tasks.count
        return count == 2 && again.question == nil
    },
    DeviceCheck("finds nothing in small talk") {
        let (world, memo, _) = try await trial("What a lovely day it was. We walked along the river and talked about the old house. The soup was good.")
        let run = try await world.start(memoToTasks, memo)
        if let question = run.question { throw Failure(problem: "It asked: \(question.changes.map(\.summary))") }
        return run.status == .done
    },
    DeviceCheck("reads a long memo in parts") {
        let talk = String(repeating: "Then we talked about the weather and about the garden for a while. ", count: 250)
        let (world, memo, _) = try await trial(talk + "I have to call Kim on Friday at three. " + talk)
        let changes = try await world.start(memoToTasks, memo).question?.changes.map(\.summary) ?? []
        guard changes.contains(where: { $0.contains("Kim") }) else { throw Failure(problem: "It asked: \(changes)") }
        return true
    },
    DeviceCheck("Reminders keeps a task's mark") {
        let mark = "check\(UUID().uuidString.prefix(8))-1"
        let task = NewTask(title: "A check by Memos", due: "Friday 8 January 2027 at 15:00", said: nil, from: "Voice memo, \(mark)")
        try await reminders.add(task)
        let isThere = try await reminders.has(mark)
        try await reminders.remove(mark)
        let isGone = try await !reminders.has(mark)
        return isThere && isGone
    },
]

private let twoTasks = "Hello, it's me. I have to call Kim on Friday at three in the afternoon. And we still need to buy paint for the kitchen."

private actor TrialList: ReminderList {
    private(set) var tasks: [NewTask] = []
    func has(_ mark: String) -> Bool { tasks.contains { $0.mark == mark } }
    func add(_ task: NewTask) { tasks.append(task) }
}

/// The app's own World with these words instead of a sound, recorded on Wednesday 6 January 2027.
private func trial(_ words: String) async throws -> (World, Memo, TrialList) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sound = folder.appendingPathComponent("sound.m4a")
    try Data(words.utf8).write(to: sound)
    let library = Library(folder.appendingPathComponent("memos")), list = TrialList()
    let world = memoWorld(model: OnDevice(holding: 4096), library: library, reminders: list, store: MemoryStore()) { _ in words }
    let memo = try await library.add(sound, name: "Check", recordedAt: Date(timeIntervalSince1970: 1_799_226_000), zone: TimeZone(identifier: "Europe/Paris") ?? .gmt)
    return (world, memo.memo, list)
}
