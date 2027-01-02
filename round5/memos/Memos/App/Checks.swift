import Foundation
import MemosKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and Reminders that aren't real.
let checks: [DeviceCheck] = [
    DeviceCheck("finds the tasks and their days") {
        let run = try await trial(said).start(memoTasks, sample)
        let tasks = try run.question?.changes.first?.input.decoded(as: TodoList.self).tasks ?? []
        return tasks.contains { $0.task.contains("Kim") && $0.when == "Sun 3 Jan 2027, 09:00" } && tasks.contains { $0.task.localizedCaseInsensitiveContains("milk") && $0.when == nil }
    },
    DeviceCheck("adds after a yes, and only once") {
        let world = trial(said)
        let first = try await world.approve(world.start(memoTasks, sample))
        let second = try await world.start(memoTasks, sample)
        return first.output?.kind == .added && second.output?.kind == .alreadyAdded
    },
    DeviceCheck("finds no task in a story") {
        try await trial("We went to the lake yesterday and it was lovely. The water was warm.").start(memoTasks, sample).output?.kind == .noTasks
    },
    DeviceCheck("reads an hour with 4096 tokens") {
        let hour = (1 ... 900).map { $0 % 300 == 0 ? "I have to call person\($0) tomorrow at nine." : "The weather was mild and we talked for long." }.joined(separator: " ")
        let run = try await trial(hour).start(memoTasks, sample)
        let tasks = try run.question?.changes.first?.input.decoded(as: TodoList.self).tasks ?? []
        return [300, 600, 900].allSatisfy { number in tasks.contains { $0.task.contains("\(number)") } }
    },
]

private let said = "Right. I have to call Kim tomorrow at nine. And we need milk, so buy some. The film was great."
/// Saturday 2 January 2027, 14:00 in Nairobi.
private let sample = Memo(code: "check", file: "", recordedAt: Date(timeIntervalSince1970: 1_798_887_600), timeZone: "Africa/Nairobi")

private actor Pretend: RemindersList {
    private var lists: [TodoList] = []
    func count(ofMemo code: String) -> Int { lists.filter { $0.code == code }.map(\.tasks.count).reduce(0, +) }
    func add(_ list: TodoList) { lists.append(list) }
}

private func trial(_ words: String) -> World {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/added.json")
    return memoWorld("check", model: OnDevice(holding: 4096), store: MemoryStore(), reminders: OnceOnly(Pretend(), remembering: file)) { _ in words }
}
