import Foundation
import MemosKit
import Swarm
import SwarmCommands

// For checks and runs with written replies. The app has its own World, in App/World.swift.
// A real run here needs a model on this machine: words from a memo may not go to one in the cloud, and `check` says so.
let here = try World(
    "this machine",
    models: [.standard: OpenAICompatible(url: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "qwen3:4b", holds: 4096)],
    store: FileStore(URL(fileURLWithPath: ".swarm/runs"))
)
// The id of a memo is then a text file with its words.
.providing(writeDown) { memo in try String(contentsOfFile: memo.id, encoding: .utf8) }
.providing(findTasks) { _ in nil }
.providing(addTasks) { new in
    for task in new.tasks { print([task.title, task.day, task.time, task.note].compactMap(\.self).joined(separator: " | ")) }
    return Nothing()
}

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [memoTasks], sources: URL(fileURLWithPath: "..")).main()
