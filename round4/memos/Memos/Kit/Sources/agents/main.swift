import Foundation
import MemosKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
import SwarmTesting
// This app refuses models in the cloud. Without Apple's model there are only scripted runs: `--scripted`.
let model: any Model = Scripted([], reach: .nowhere)
#endif

/// Prints instead of adding.
private struct Printed: ReminderList {
    func has(_: String) async throws -> Bool { false }
    func add(_ task: NewTask) async throws { print("\(task.title) \(task.due ?? "")") }
}

// For checks and runs in Terminal. The app has its own World, in App/World.swift.
let here = try memoWorld(
    model: model, library: Library(URL(fileURLWithPath: ".swarm/memos")), reminders: Printed(), store: FileStore(URL(fileURLWithPath: ".swarm/runs"))
) { _ in throw Failure(problem: "Sound is only written down in the app") }

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [memoToTasks, findTasks], sources: URL(fileURLWithPath: "..")).main()
